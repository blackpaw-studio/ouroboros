#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Fill Binaries/ with symlinks to locally built (or unzipped) binary targets, for OUROBOROS_LOCAL_BINARIES=1.
#
# usage: Scripts/link-local-binaries.sh <dir> [<dir>...]
#
# Each <dir> is searched for ToolchainKit.xcframework and OpenSSL.xcframework; the first match wins. Nothing is copied.
# Idempotent. Fails if either is missing, before linking anything, and refuses to replace anything in Binaries/ that is
# not a symlink.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
BIN=$REPO/Binaries
NAMES=(ToolchainKit.xcframework OpenSSL.xcframework)

die() { echo "$*" >&2; exit 1; }

find_artifact() {  # find_artifact <name> <dir>...
  local name=$1 dir; shift
  for dir in "$@"; do
    [[ -d $dir/$name ]] && { (cd "$dir/$name" && pwd -P); return; }
  done
  return 1
}

link() {  # link <artifact> <name in Binaries/>
  local target=$1 dest=$BIN/$2
  if [[ -L $dest ]]; then
    [[ $(readlink "$dest") == "$target" ]] && { echo "ok   $dest"; return; }
    rm "$dest"                       # a link only: rm never follows it
  fi
  ln -s "$target" "$dest"; echo "link $dest -> $target"
}

[[ $# -ge 1 ]] || die "usage: $0 <dir> [<dir>...]"
[[ ! -L $BIN ]] || die "refusing: $BIN is a symlink"

targets=()
for name in "${NAMES[@]}"; do
  target=$(find_artifact "$name" "$@") || die "missing: $name in $*"
  [[ -L $BIN/$name || ! -e $BIN/$name ]] || die "refusing: $BIN/$name exists and is not a symlink"
  targets+=("$target")
done

mkdir -p "$BIN"
for i in "${!NAMES[@]}"; do link "${targets[$i]}" "${NAMES[$i]}"; done
