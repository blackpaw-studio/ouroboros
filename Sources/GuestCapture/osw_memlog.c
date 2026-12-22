// SPDX-License-Identifier: Apache-2.0
// See osw_memlog.h.
#include "osw_memlog.h"
#include "osw_safefile.h"
#include <fcntl.h>
#include <mach/mach.h>
#include <errno.h>
#include <pthread.h>
#include <sys/stat.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <os/proc.h>
#endif

#define PATH_CAPACITY 1024
#define LINE_CAPACITY 96

static pthread_t g_thread;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_wake = PTHREAD_COND_INITIALIZER;
static int g_started;
static _Atomic int g_running;
static char g_path[PATH_CAPACITY];
static osw_memlog_reader g_reader;
static unsigned g_interval_ms;
static size_t g_max_bytes;
// Sampler-thread state: the whole file's current text, so a full file can be rewritten without reading it back.
static char *g_text;
static size_t g_length;
static int g_fd = -1;
static _Atomic unsigned long long g_wakeups;

osw_memlog_reading osw_memlog_read_system(void) {
    osw_memlog_reading reading = {0, 0};
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) reading.footprint_bytes = info.phys_footprint;
#if TARGET_OS_IOS
    reading.available_bytes = (uint64_t)os_proc_available_memory();
#endif
    return reading;
}

static uint64_t unix_ms(void) { return clock_gettime_nsec_np(CLOCK_REALTIME) / 1000000ULL; }

/// O_NONBLOCK so a FIFO the guest swapped in at this name fails the open (ENXIO) instead of blocking the sampler.
static int open_log(void) {
    return open(g_path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0644);
}

/// Drops the oldest half (to a line boundary) and swaps the shortened file into place, so a reader sees the old file
/// or the new one, never half of either. The tracked text changes only once the swap has succeeded: when it can't
/// (a folder at the name, no room, a full disk), the file and the text stay as they were and the caller stops
/// appending at the cap.
static void compact(void) {
    size_t from = g_length / 2;
    while (from < g_length && g_text[from - 1] != '\n') from++;
    if (from >= g_length) return;   // not even one whole line to keep
    if (osw_file_replace(g_path, g_text + from, g_length - from) != 0) return;
    memmove(g_text, g_text + from, g_length - from);
    g_length -= from;
    if (g_fd >= 0) close(g_fd);
    g_fd = open_log();
}

static void append_sample(void) {
    osw_memlog_reading reading = g_reader();
    char line[LINE_CAPACITY];
    int n = snprintf(line, sizeof(line), "%llu %llu %llu\n", (unsigned long long)unix_ms(),
                     (unsigned long long)reading.footprint_bytes, (unsigned long long)reading.available_bytes);
    if (n <= 0 || (size_t)n >= sizeof(line)) return;
    if (g_length + (size_t)n > g_max_bytes) compact();
    if (g_length + (size_t)n > g_max_bytes || g_fd < 0) return;   // a cap too small for one line, or no file
    memcpy(g_text + g_length, line, (size_t)n);
    g_length += (size_t)n;
    if (write(g_fd, line, (size_t)n) != n) { close(g_fd); g_fd = -1; }
}

/// Sleeps until the next sample is due or a stop is signalled: one wake a sample, and a stop wakes it at once.
static void *sampler_main(void *unused) {
    (void)unused;
    pthread_mutex_lock(&g_lock);
    while (atomic_load(&g_running)) {
        pthread_mutex_unlock(&g_lock);
        append_sample();
        pthread_mutex_lock(&g_lock);
        struct timespec interval;
        // A signalled stop or a spurious wake returns early: the loop re-checks, and only the due time takes a sample.
        uint64_t due = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)g_interval_ms * 1000000ULL;
        while (atomic_load(&g_running)) {
            uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (now >= due) break;
            uint64_t left = due - now;
            interval.tv_sec = (time_t)(left / 1000000000ULL);
            interval.tv_nsec = (long)(left % 1000000000ULL);
            pthread_cond_timedwait_relative_np(&g_wake, &g_lock, &interval);
            atomic_fetch_add(&g_wakeups, 1);
        }
    }
    pthread_mutex_unlock(&g_lock);
    return NULL;
}

int osw_memlog_start_with(const char *dir, osw_memlog_reader reader, unsigned interval_ms, size_t max_bytes) {
    if (dir == NULL || dir[0] == '\0' || interval_ms == 0 || max_bytes < LINE_CAPACITY) return -1;
    osw_memlog_stop();
    if (snprintf(g_path, sizeof(g_path), "%s/%s", dir, OSW_MEMLOG_FILE) >= (int)sizeof(g_path)) return -1;
    g_text = malloc(max_bytes);
    if (!g_text) return -1;
    g_length = 0;
    atomic_store(&g_wakeups, 0);
    g_reader = reader ? reader : osw_memlog_read_system;
    g_interval_ms = interval_ms;
    g_max_bytes = max_bytes;
    // Fresh: a file left by an earlier guest in the same folder is not this run's. Never follows a planted link.
    unlink(g_path);
    g_fd = open_log();
    if (g_fd < 0) { free(g_text); g_text = NULL; return -1; }
    atomic_store(&g_running, 1);
    if (pthread_create(&g_thread, NULL, sampler_main, NULL) != 0) {
        atomic_store(&g_running, 0);
        close(g_fd); g_fd = -1;
        free(g_text); g_text = NULL;
        return -1;
    }
    g_started = 1;
    return 0;
}

int osw_memlog_start(const char *dir) {
    return osw_memlog_start_with(dir, NULL, OSW_MEMLOG_INTERVAL_MS, OSW_MEMLOG_MAX_BYTES);
}

unsigned long long osw_memlog_wakeup_count(void) { return atomic_load(&g_wakeups); }

void osw_memlog_stop(void) {
    if (!g_started) return;
    pthread_mutex_lock(&g_lock);
    atomic_store(&g_running, 0);
    pthread_cond_signal(&g_wake);
    pthread_mutex_unlock(&g_lock);
    pthread_join(g_thread, NULL);
    g_started = 0;
    if (g_fd >= 0) { close(g_fd); g_fd = -1; }
    free(g_text);
    g_text = NULL;
    g_length = 0;
}
