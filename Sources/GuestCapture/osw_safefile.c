// SPDX-License-Identifier: Apache-2.0
// See osw_safefile.h.
#include "osw_safefile.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define PATH_CAPACITY 1100

int osw_file_replace(const char *path, const void *bytes, size_t length) {
    if (path == NULL || path[0] == '\0') return -1;
    // mkstemp creates the file with O_EXCL under a name nobody could have planted, so it never opens a link, a FIFO
    // or anything else that was there first. The name sits beside `path` so the rename stays on one volume.
    char temp[PATH_CAPACITY];
    if (snprintf(temp, sizeof(temp), "%s.XXXXXX", path) >= (int)sizeof(temp)) return -1;
    int fd = mkstemp(temp);
    if (fd < 0) return -1;
    const char *cursor = bytes;
    size_t left = length;
    while (left > 0) {
        ssize_t written = write(fd, cursor, left);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) { close(fd); unlink(temp); return -1; }
        cursor += written;
        left -= (size_t)written;
    }
    // mkstemp's 0600 would hide the file from a reader that isn't the writer's own user.
    int chmod_failed = fchmod(fd, 0644) != 0;
    if (close(fd) != 0 || chmod_failed || rename(temp, path) != 0) { unlink(temp); return -1; }
    return 0;
}
