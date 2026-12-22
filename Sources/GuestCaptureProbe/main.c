// SPDX-License-Identifier: Apache-2.0
// Test probe for GuestCapture: installs capture into <dir>, then misbehaves on purpose.
// Usage: GuestCaptureProbe <dir> segv|leaf|exception-escapes|trap|abort|exception|flood|print-then-segv|hang|short-hang|memory|memlog-fake-short|memlog-fake-capped|memlog-real|
//   safefile-fifo|safefile-symlink|safefile-folder|memlog-fifo-temp|memlog-compaction-fails|memlog-wakeups|memlog-stop-prompt
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <time.h>
#include <stdatomic.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include "GuestCapture.h"

static void crash_null(void) {
    volatile int *pointer = NULL;
    *pointer = 1;
}

// A frameless leaf that faults: the handler's own backtrace can't see it, only the saved pc can.
__attribute__((noinline, used)) void osw_probe_leaf_fault(volatile int *pointer) {
    *pointer = 1;
}

// Blocks the main queue for `ms` (passed as the context). Not a tail call, so it stays on the stack the watchdog walks.
__attribute__((noinline, used, disable_tail_calls)) void osw_probe_block_main(void *ms) {
    usleep((useconds_t)((uintptr_t)ms * 1000));
    __asm__ volatile("" ::: "memory");
}

static void stop_and_exit(void *unused) {
    (void)unused;
    osw_watch_stop();
    exit(0);
}

/// Watches the probe's own main thread: blocks it for `block_ms` after a short idle, then stops the watch and exits.
static void watch_then_block(const char *dir, unsigned block_ms) {
    if (osw_watch_start(dir) != 0) exit(67);
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                     (void *)(uintptr_t)block_ms, osw_probe_block_main);
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (300 + block_ms + 700) * NSEC_PER_MSEC), dispatch_get_main_queue(),
                     NULL, stop_and_exit);
    CFRunLoopRun();   // not dispatch_main(): that exits the main thread, which the watchdog must be able to walk
    exit(69);
}

static void watch_memory(const char *dir) {
    if (osw_watch_start(dir) != 0) exit(67);
    size_t size = 64 * 1024 * 1024;
    volatile char *block = malloc(size);
    if (!block) exit(68);
    for (size_t i = 0; i < size; i += 4096) block[i] = (char)i;   // touch every page so it counts
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), NULL, stop_and_exit);
    CFRunLoopRun();   // not dispatch_main(): that exits the main thread, which the watchdog must be able to walk
    exit(69);
}

// An injected reader for the sampler: footprint counts 1000, 1001, ... and available memory falls from 9000.
static _Atomic uint64_t g_fake_reads;
static osw_memlog_reading fake_reading(void) {
    uint64_t n = atomic_fetch_add(&g_fake_reads, 1);   // the sampler's thread reads, the main thread watches the count
    osw_memlog_reading reading = {1000 + n, 9000 - n};
    return reading;
}

/// Samples until `reads` readings were taken (the fake reader counts them; the real one is judged by the file's size),
/// so the probe doesn't depend on how fast a loaded machine wakes threads. Gives up after 10 s.
static void sample_memory_log(const char *dir, int fake, unsigned interval_ms, size_t max_bytes, unsigned reads) {
    if (osw_memlog_start_with(dir, fake ? fake_reading : NULL, interval_ms, max_bytes) != 0) exit(67);
    char path[1024];
    snprintf(path, sizeof(path), "%s/%s", dir, OSW_MEMLOG_FILE);
    for (int waited_ms = 0; waited_ms < 10000; waited_ms += 5) {
        struct stat info;
        if (fake ? g_fake_reads >= reads : (stat(path, &info) == 0 && info.st_size >= 60)) break;
        usleep(5000);
    }
    osw_memlog_stop();
    exit(0);
}

// MARK: Hardening scenarios. Each plants what a hostile guest could plant, then checks the code under test.

static void write_text(const char *path, const char *text) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) exit(71);
    if (write(fd, text, strlen(text)) < 0) exit(71);
    close(fd);
}

static void path_in(char *out, size_t size, const char *dir, const char *name) { snprintf(out, size, "%s/%s", dir, name); }

static void replace_scenario(const char *dir, const char *mode) {
    char target[1024], temp[1024], victim[1024];
    path_in(target, sizeof(target), dir, "target");
    path_in(temp, sizeof(temp), dir, "target.tmp");
    path_in(victim, sizeof(victim), dir, "victim");
    const char *contents = "new contents";
    if (strcmp(mode, "safefile-fifo") == 0) {
        if (mkfifo(temp, 0644) != 0) exit(72);               // the name the old helper wrote through
        if (osw_file_replace(target, contents, strlen(contents)) != 0) exit(73);
    } else if (strcmp(mode, "safefile-symlink") == 0) {
        write_text(victim, "keep");
        if (symlink(victim, temp) != 0 || symlink(victim, target) != 0) exit(72);
        if (osw_file_replace(target, contents, strlen(contents)) != 0) exit(73);
    } else {   // safefile-folder
        if (mkdir(target, 0755) != 0) exit(72);
        if (osw_file_replace(target, contents, strlen(contents)) == 0) exit(73);   // can't replace a folder
    }
    exit(0);
}

static void memlog_scenario(const char *dir, const char *mode) {
    char path[1024];
    path_in(path, sizeof(path), dir, "memlog.txt.tmp");
    if (strcmp(mode, "memlog-fifo-temp") == 0) {
        if (mkfifo(path, 0644) != 0) exit(72);
        sample_memory_log(dir, 1, 1, 400, 60);
    }
    if (strcmp(mode, "memlog-compaction-fails") == 0) {
        // The sampler already holds its file open; a folder nobody can add to makes every compaction fail.
        if (osw_memlog_start_with(dir, fake_reading, 1, 400) != 0) exit(67);
        for (int waited = 0; waited < 5000 && atomic_load(&g_fake_reads) < 3; waited++) usleep(1000);
        if (chmod(dir, 0555) != 0) exit(72);
        uint64_t target_reads = atomic_load(&g_fake_reads) + 60;
        for (int waited = 0; waited < 10000 && atomic_load(&g_fake_reads) < target_reads; waited++) usleep(1000);
        osw_memlog_stop();
        chmod(dir, 0755);
        exit(0);
    }
    if (strcmp(mode, "memlog-wakeups") == 0) {
        if (osw_memlog_start_with(dir, fake_reading, 100, OSW_MEMLOG_MAX_BYTES) != 0) exit(67);
        for (int waited = 0; waited < 10000 && atomic_load(&g_fake_reads) < 5; waited++) usleep(1000);
        osw_memlog_stop();
        char counts[64], where[1024];
        snprintf(counts, sizeof(counts), "%llu %llu", (unsigned long long)atomic_load(&g_fake_reads),
                 (unsigned long long)osw_memlog_wakeup_count());
        path_in(where, sizeof(where), dir, "wakeups.txt");
        write_text(where, counts);
        exit(0);
    }
    // memlog-stop-prompt: a 60 s interval; stopping must not wait for it.
    if (osw_memlog_start_with(dir, fake_reading, 60000, OSW_MEMLOG_MAX_BYTES) != 0) exit(67);
    for (int waited = 0; waited < 5000 && atomic_load(&g_fake_reads) < 1; waited++) usleep(1000);
    uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    osw_memlog_stop();
    exit(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began < 500ULL * 1000000ULL ? 0 : 70);
}

int main(int argc, char **argv) {
    if (argc < 3) return 64;
    alarm(20);   // a scenario that blocks on a planted FIFO dies here instead of hanging the test run
    if (osw_capture_install(argv[1]) != 0) return 65;
    const char *mode = argv[2];
    if (strncmp(mode, "safefile-", 9) == 0) replace_scenario(argv[1], mode);
    if (strncmp(mode, "memlog-", 7) == 0 && strstr("memlog-fifo-temp memlog-compaction-fails memlog-wakeups memlog-stop-prompt", mode)) {
        memlog_scenario(argv[1], mode);
    }
    // Past the watchdog's worst case (the threshold plus a tick before the ping goes out and a tick before it's
    // noticed), with room for tick drift; exactly the worst case missed the hang whenever the ticks ran late.
    if (strcmp(mode, "hang") == 0) watch_then_block(argv[1], OSW_WATCH_HANG_MS + 2 * OSW_WATCH_TICK_MS + 700);
    if (strcmp(mode, "short-hang") == 0) watch_then_block(argv[1], 200);
    if (strcmp(mode, "memory") == 0) watch_memory(argv[1]);
    if (strcmp(mode, "memlog-fake-short") == 0) sample_memory_log(argv[1], 1, 5, OSW_MEMLOG_MAX_BYTES, 4);
    if (strcmp(mode, "memlog-fake-capped") == 0) sample_memory_log(argv[1], 1, 1, 400, 60);
    if (strcmp(mode, "memlog-real") == 0) sample_memory_log(argv[1], 0, 5, OSW_MEMLOG_MAX_BYTES, 0);
    if (strcmp(mode, "segv") == 0) crash_null();
    if (strcmp(mode, "leaf") == 0) osw_probe_leaf_fault(NULL);
    if (strcmp(mode, "trap") == 0) raise(SIGTRAP);
    if (strcmp(mode, "abort") == 0) abort();
    if (strcmp(mode, "exception") == 0) {
        const char *frames[] = {"0 probe 0x1 main + 4", "1 probe 0x2 start + 1"};
        osw_capture_record_exception("NSInvalidArgumentException", "-[Foo bar]: unrecognized selector\nsent to instance", frames, 2);
        abort();
    }
    if (strcmp(mode, "exception-escapes") == 0) {
        const char *frames[] = {"0 probe 0x1 main + 4"};
        osw_capture_record_exception("My\\nError\nName", "C:\\new\\folder\nsecond", frames, 1);
        abort();
    }
    if (strcmp(mode, "flood") == 0) {
        char line[1024];
        memset(line, 'x', sizeof(line) - 1);
        line[sizeof(line) - 1] = '\n';
        for (int i = 0; i < 2048; i++) fwrite(line, 1, sizeof(line), stderr);
        usleep(200000);
        crash_null();
    }
    if (strcmp(mode, "print-then-segv") == 0) {
        printf("booting\n");
        fprintf(stderr, "Fatal error: Unexpectedly found nil\n");
        crash_null();
    }
    return 66;
}
