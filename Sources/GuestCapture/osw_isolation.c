// SPDX-License-Identifier: Apache-2.0
// See osw_isolation.h.
#include "osw_isolation.h"
#include "osw_safefile.h"
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define PATH_CAPACITY 1100
#define REPORT_CAPACITY 64
/// errSecSuccess. The Security headers aren't needed for anything else here.
#define FOUND 0

static uint64_t real_now_ms(void *context) {
    (void)context;
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ULL;
}

static void real_sleep_ms(void *context, uint32_t ms) {
    (void)context;
    usleep((useconds_t)ms * 1000);
}

static int path_for(char *out, const char *dir, const char *name) {
    int length = snprintf(out, PATH_CAPACITY, "%s/%s", dir, name);
    return length > 0 && length < PATH_CAPACITY;
}

static void write_report(const char *dir, osw_isolation_codes codes) {
    char path[PATH_CAPACITY], line[REPORT_CAPACITY];
    if (!path_for(path, dir, OSW_ISOLATION_REPORT_FILE)) return;
    int length = snprintf(line, sizeof(line), "isolation 1 %d %d %d\n", codes.save, codes.read, codes.marker);
    if (length > 0 && length < (int)sizeof(line)) osw_file_replace(path, line, (size_t)length);
}

int osw_isolation_refuses(osw_isolation_codes codes, int is_proof) { return is_proof && codes.marker == FOUND; }

int osw_isolation_finish(const char *dir, osw_isolation_codes codes, int is_proof, uint32_t window_ms,
                         osw_isolation_now_ms_fn now_ms, osw_isolation_sleep_ms_fn sleep_ms, void *context) {
    if (!now_ms) now_ms = real_now_ms;
    if (!sleep_ms) sleep_ms = real_sleep_ms;
    uint64_t start = now_ms(context);
    char reply[PATH_CAPACITY];
    int can_reply = dir && path_for(reply, dir, OSW_ISOLATION_REPLY_FILE);
    if (dir) write_report(dir, codes);
    struct stat info;
    while (!(can_reply && lstat(reply, &info) == 0)) {
        uint64_t waited = now_ms(context) - start;
        if (waited >= window_ms) break;
        uint64_t left = window_ms - waited;
        sleep_ms(context, left < OSW_ISOLATION_POLL_MS ? (uint32_t)left : OSW_ISOLATION_POLL_MS);
    }
    return !osw_isolation_refuses(codes, is_proof);
}
