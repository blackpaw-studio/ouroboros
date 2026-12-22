# SPDX-License-Identifier: Apache-2.0
"""Python twin of lib/refuse-symlinked-output.sh: refuse to write through a symlink.

A build input can be a link into another checkout. Deleting or writing through such a link would damage
that checkout, so a script that does either calls `refuse_symlinked_output(root, *paths)` first.
Relative paths are taken from the current directory and made absolute without resolving links (`.` folds away). Below `root` every component is checked. Outside it, links owned by root (/tmp, /var) are allowed.
"""
import os
import sys
from pathlib import Path


def refuse_symlinked_output(root, *paths) -> None:
    root = os.path.abspath(root)
    for raw in paths:
        if ".." in Path(os.fspath(raw)).parts:
            print(f"refusing: {raw} has a '..' component; pass a path without it", file=sys.stderr)
            sys.exit(1)
        p = os.path.abspath(raw)  # folds `.` and repeated separators; no `..` is left
        below = p == root or p.startswith(root + os.sep)
        cur = ""
        for part in Path(p).parts[1:]:
            cur = f"{cur}{os.sep}{part}"
            if below and len(cur) <= len(root):
                continue
            if not os.path.islink(cur):
                continue
            if not below and os.lstat(cur).st_uid == 0:
                continue
            print(f"refusing: {cur} is a symlink, so {p} would write into another folder", file=sys.stderr)
            sys.exit(1)
