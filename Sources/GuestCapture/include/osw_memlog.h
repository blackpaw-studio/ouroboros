// SPDX-License-Identifier: Apache-2.0
// The guest's memory log. Plain C so the macOS probe tests run it.
#ifndef OSW_MEMLOG_H
#define OSW_MEMLOG_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The file the sampler appends to, inside the capture folder.
#define OSW_MEMLOG_FILE "memlog.txt"
/// How often the real sampler takes a reading.
#define OSW_MEMLOG_INTERVAL_MS 1000
/// The most bytes the file holds (about 50 minutes of lines). A full file drops its oldest half, so the newest
/// samples are always there for the host to read the window of the build it cares about.
#define OSW_MEMLOG_MAX_BYTES (64 * 1024)

typedef struct {
    uint64_t footprint_bytes;   /// `phys_footprint`: what iOS counts against the process.
    uint64_t available_bytes;   /// `os_proc_available_memory()`; 0 where the system can't say (macOS).
} osw_memlog_reading;

typedef osw_memlog_reading (*osw_memlog_reader)(void);

/// The system's own reading: what the sampler uses when no reader is injected.
osw_memlog_reading osw_memlog_read_system(void);

/// Starts sampling into `dir/memlog.txt` (created empty first, so a stale file never survives): one line
/// `<unix ms> <footprint bytes> <available bytes>` per sample, the first at once, then every `OSW_MEMLOG_INTERVAL_MS`.
/// The log never grows past `OSW_MEMLOG_MAX_BYTES`. A started sampler is stopped first. Returns 0 on success, -1 when
/// `dir` is unusable. Safe from any thread; the sampler runs on its own thread and never touches the main one.
int osw_memlog_start(const char *dir);

/// The same with an injected reader (NULL = the system's), interval and cap, for tests.
int osw_memlog_start_with(const char *dir, osw_memlog_reader reader, unsigned interval_ms, size_t max_bytes);

/// How many times the sampler thread has woken since the last start, counting the wake that ends it. For tests: it
/// should be about one per sample, not one every few milliseconds.
unsigned long long osw_memlog_wakeup_count(void);

/// Stops sampling and waits for the thread. Safe when nothing is running.
void osw_memlog_stop(void);

#ifdef __cplusplus
}
#endif

#endif
