// SPDX-License-Identifier: Apache-2.0
// Writing a file into a folder the guest controls. Plain C so the macOS probe tests run it.
#ifndef OSW_SAFEFILE_H
#define OSW_SAFEFILE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Replaces `path` with `length` bytes, whole or not at all. The bytes go to a new file created exclusively under a
/// random name in the same folder (so a link, FIFO or file planted at any predictable name is never opened), which is
/// then renamed over `path`: a link at `path` is replaced, never written through, and nothing blocks. Mode 0644.
/// Returns 0 on success; -1 on any failure, with no temporary file left behind.
int osw_file_replace(const char *path, const void *bytes, size_t length);

#ifdef __cplusplus
}
#endif

#endif
