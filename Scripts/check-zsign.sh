#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Check that Sources/CZsign is exactly the pinned upstream zsign plus Sources/CZsign/patches.
#
# usage: Scripts/check-zsign.sh [<zsign clone>]
#
# Without a clone it fetches the pinned commit from GitHub. Nothing in the repo or the clone is changed.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
VENDOR=$REPO/Sources/CZsign
UPSTREAM=https://github.com/zhlynn/zsign
PIN=$(sed -n 's/^- Commit: `\([0-9a-f]\{40\}\)`$/\1/p' "$VENDOR/UPSTREAM.md")

# Ours, not upstream's.
OURS=(CZsign.cpp include/CZsign.h UPSTREAM.md)
# Upstream's, as paths under its src/.
FILES=(
  archo.cpp archo.h macho.cpp macho.h openssl.cpp openssl.h signing.cpp signing.h
  common/common.h common/mach-o.h
  common/fs.cpp common/fs.h common/json.cpp common/json.h common/log.cpp common/log.h
  common/sha.cpp common/sha.h common/util.cpp common/util.h
)

die() { echo "$*" >&2; exit 1; }

[[ -n $PIN ]] || die "no commit in $VENDOR/UPSTREAM.md"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

CLONE=${1:-}
if [[ -z $CLONE ]]; then
  CLONE=$WORK/clone
  git init -q "$CLONE"
  git -C "$CLONE" fetch -q --depth 1 "$UPSTREAM" "$PIN"
fi

# The expected tree: upstream at the pin, patched, reduced to the files listed above.
mkdir "$WORK/upstream" "$WORK/expected"
git -C "$CLONE" archive "$PIN" LICENSE src | tar -x -C "$WORK/upstream"
for patch in "$VENDOR"/patches/*.patch; do
  patch -s -f -F0 -p1 -d "$WORK/upstream" < "$patch" || die "doesn't apply: $patch"
done
mkdir "$WORK/expected/common"
cp "$WORK/upstream/LICENSE" "$WORK/expected/LICENSE"
for file in "${FILES[@]}"; do cp "$WORK/upstream/src/$file" "$WORK/expected/$file"; done

# The vendored tree without our own files; anything else that was added or edited shows up in the diff.
cp -R "$VENDOR" "$WORK/actual"
for file in "${OURS[@]}"; do rm "$WORK/actual/$file"; done
rm -r "$WORK/actual/patches"
rmdir "$WORK/actual/include"

diff -r "$WORK/expected" "$WORK/actual" || die "Sources/CZsign differs from zsign $PIN plus its patches"
echo "ok   Sources/CZsign is zsign $PIN plus $(ls "$VENDOR/patches" | wc -l | tr -d ' ') patch"
