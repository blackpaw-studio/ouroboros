// SPDX-License-Identifier: Apache-2.0
// Whether the guest's code could read what the app keeps in its Keychain. Plain C so the macOS
// tests run it on a fake clock; the Keychain calls are in the guest.
//
// The app saves a harmless marker under a name that is new for each launch. Before LiveProcess loads any guest code it
// saves and reads an item of its own, looks for the marker, and writes the three status codes to
// `<capture folder>/isolation`. The guest can write to that folder too, so no guest code is loaded until the app has read
// the report and said so, or until the window is over, and the app reads nothing after its own window, which ends first.
#ifndef OSW_ISOLATION_H
#define OSW_ISOLATION_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The status codes, for the app. The app's answer, an empty file. DEBUG only: what the app makes the marker's code be.
#define OSW_ISOLATION_REPORT_FILE "isolation"
#define OSW_ISOLATION_REPLY_FILE "isolation-read"
#define OSW_ISOLATION_FORCED_FILE "isolation-forced"
/// In place of a status code: the Keychain wasn't asked, or didn't answer in time.
#define OSW_ISOLATION_NOT_RUN (-2147483647)
/// How long the extension waits for the app. The app's own window starts before the extension does, and is no longer.
#define OSW_ISOLATION_WINDOW_MS 8000
#define OSW_ISOLATION_POLL_MS 2

typedef struct {
    int32_t save;     /// Saving the extension's own item.
    int32_t read;     /// Reading it back.
    int32_t marker;   /// Looking for the app's marker.
} osw_isolation_codes;

typedef uint64_t (*osw_isolation_now_ms_fn)(void *context);
typedef void (*osw_isolation_sleep_ms_fn)(void *context, uint32_t ms);

/// 1 when the guest must not be loaded: the marker was found, and here that proves something (`is_proof`: not on a
/// simulator). The same cases `IsolationOutcome` in EditRunKit calls exposed.
int osw_isolation_refuses(osw_isolation_codes codes, int is_proof);

/// Writes the report into `dir`, then waits for the app's answer or for `window_ms`, also when the report couldn't be
/// written. 1 when the guest may be loaded now, 0 when it must never be. `now_ms` and `sleep_ms` may be NULL for the real
/// ones.
int osw_isolation_finish(const char *dir, osw_isolation_codes codes, int is_proof, uint32_t window_ms,
                         osw_isolation_now_ms_fn now_ms, osw_isolation_sleep_ms_fn sleep_ms, void *context);

#ifdef __cplusplus
}
#endif

#endif
