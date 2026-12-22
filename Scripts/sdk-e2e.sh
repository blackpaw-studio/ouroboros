#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# End-to-end check of the on-device SDK download, on the Mac: serve the real Xcode .xip from a
# local Range server, install the iOS SDK with the app's code (SDKFetchE2E, release build),
# and compare the result with the reference slice byte for byte.
#
# usage: Scripts/sdk-e2e.sh <xip> [slice-dir]
#   XIP   an Xcode .xip on disk (read-only); ignored with XIP_URL
#   SLICE default: $OUROBOROS_INPUTS/slice/iphoneos, else work/dist/slice/iphoneos (read-only); "-" (arg or env) means no
#         reference slice: skip the byte diff and instead compile the samples against the installed SDK
#   XIP_URL env: install from this remote .xip (Apple's host) instead of a local server; needs your own download
#         cookie in $COOKIE_ENV (default APPLE_DOWNLOAD_COOKIE). It is read from the environment only.
#   OUT   env: install dir (default: a fresh temp dir, deleted afterwards unless KEEP=1)
#   PROFILE env: device (default: the iPhone's 2 runs at once, 8 MB requests) or mac (4 runs, one request each)
#   FRONTEND_KIT env: a folder with bin/swift-frontend, resource-dir/ and lib/swift/host/plugins/ (the app's compiler
#         built for macOS); the samples then compile with it. Without it (or with FRONTEND_KIT_ERROR=<why>) they compile
#         with Xcode's frontend and the toolchain report says the app's compiler was unavailable
#   TOOLCHAIN_REPORT env: with SLICE=-, write toolchain_check.py's JSON (SDK compiler vs the app's) to this path
#   CONCURRENCY, WINDOW_MB env: override the profile's settings
# Builds, compiles and sample runs don't see the cookie or GitHub tokens; only a remote install keeps the cookie.
# The package is built with OUROBOROS_LOCAL_BINARIES as set in your environment.
# Run it under `heavy` if you have it (release build plus ~300 MB of xz decode). Exit 0 only on a zero diff.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
XIP="${1:-}"
SLICE="${2:-${SLICE:-${OUROBOROS_INPUTS:-$REPO/work/dist}/slice/iphoneos}}"
XIP_URL="${XIP_URL:-}"
COOKIE_ENV="${COOKIE_ENV:-APPLE_DOWNLOAD_COOKIE}"
INDEX="$REPO/Toolchain/sdk-index/$(python3 -I "$REPO/Toolchain/sdk-index/pins.py" read iphoneos resourceName).json"
OUT="${OUT:-$(mktemp -d "${TMPDIR:-/tmp}/sdk-e2e.XXXXXX")}"
STATS="$OUT/.server-stats.json"
if [ -n "$XIP_URL" ]; then
  [ -n "${!COOKIE_ENV:-}" ] || { echo "error: XIP_URL needs the download cookie in \$$COOKIE_ENV (export it first)" >&2; exit 2; }
else
  [ -r "$XIP" ] || { echo "error: no .xip at '$XIP' (pass its path, or set XIP_URL)" >&2; exit 2; }
fi
[ "$SLICE" = - ] || [ -d "$SLICE" ] || { echo "error: no slice at $SLICE" >&2; exit 2; }

# Least privilege: builds, compiles and sample runs execute code that can read the environment, so none of them sees
# GitHub tokens or the download cookie; only the install that fetches from Apple sees the cookie.
NO_TOKENS=(env -u GH_TOKEN -u GITHUB_TOKEN)
NO_SECRETS=("${NO_TOKENS[@]}" -u "$COOKIE_ENV")
if [ -n "$XIP_URL" ]; then FETCH_ENV=("${NO_TOKENS[@]}"); else FETCH_ENV=("${NO_SECRETS[@]}"); fi

SERVER_PID=""
# shellcheck disable=SC2329  # run by the trap
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
  if [ "${KEEP:-0}" != 1 ]; then rm -rf "$OUT"; fi
}
trap cleanup EXIT

echo "== build SDKFetchE2E (release)"
(cd "$REPO" && "${NO_SECRETS[@]}" swift build -c release --product SDKFetchE2E 2>&1 | tail -1)
TOOL="$(cd "$REPO" && "${NO_SECRETS[@]}" swift build -c release --show-bin-path)/SDKFetchE2E"

if [ -n "$XIP_URL" ]; then
  echo "== install from ${XIP_URL%%\?*}"
  XIP_ARGS=(--url "$XIP_URL" --cookie-env "$COOKIE_ENV")
else
  echo "== serve $XIP"
  FIFO="$OUT/.ready"
  mkfifo "$FIFO"
  python3 -I "$REPO/Toolchain/sdk-index/range_server.py" --file "$XIP" --stats "$STATS" > "$FIFO" &
  SERVER_PID=$!
  read -r READY PORT < "$FIFO"
  [ "$READY" = READY ] || { echo "error: range server didn't start" >&2; exit 3; }
  XIP_ARGS=(--url "http://127.0.0.1:$PORT/Xcode_27.2.xip")
fi

echo "== install into $OUT"
START=$(python3 -c 'import time; print(time.time())')
/usr/bin/time -l "${FETCH_ENV[@]}" "$TOOL" "${XIP_ARGS[@]}" --index "$INDEX" --out "$OUT" \
  --profile "${PROFILE:-device}" ${CONCURRENCY:+--concurrency "$CONCURRENCY"} ${WINDOW_MB:+--window-mb "$WINDOW_MB"} \
  2> "$OUT/.time.txt"
END=$(python3 -c 'import time; print(time.time())')
if [ -n "$SERVER_PID" ]; then kill -TERM "$SERVER_PID"; wait "$SERVER_PID" 2>/dev/null || true; SERVER_PID=""; fi

# shellcheck disable=SC2012  # our own install folder
INSTALLED="$(ls -d "$OUT"/iphoneos-* | head -1)"
DIFF=0
if [ "$SLICE" = - ]; then
  echo "== no reference slice: byte diff skipped"
else
  echo "== diff $INSTALLED vs $SLICE"
  if diff -r --no-dereference -x .slice-files.txt -x .sdk-manifest.json "$INSTALLED" "$SLICE"; then
    echo "zero diff"
  else
    DIFF=1; echo "DIFF FOUND"
  fi
fi

# Compile the samples against the installed SDK. Swift compiler: the app's own (FRONTEND_KIT) when there is one;
# the linker is always Xcode's. Without a kit the compile falls back to Xcode's frontend so the log still shows
# what breaks, but the toolchain report records "unavailable".
if [ "$SLICE" = - ]; then
  SDK_VERSION="$(python3 -I "$REPO/Toolchain/sdk-index/pins.py" read iphoneos sdkVersion)"
  KIT_ENV=(); VERIFIER=unavailable; KIT_REASON="${FRONTEND_KIT_ERROR:-no frontend kit was given to verify}"
  if [ -n "${FRONTEND_KIT:-}" ] && [ -x "$FRONTEND_KIT/bin/swift-frontend" ] && [ -d "$FRONTEND_KIT/resource-dir" ]; then
    VERIFIER=app; KIT_REASON=""
    # dryrun.sh adds Xcode's plugin path for the macros sample unless PLUGIN_PATH_SET; the kit's plugins replace it.
    KIT_ENV=(FRONTEND="$FRONTEND_KIT/bin/swift-frontend" RESDIR="$FRONTEND_KIT/resource-dir"
             CLANG_RT="$FRONTEND_KIT/resource-dir/libclang_rt.ios.a" PLUGIN_PATH_SET=1
             EXTRA_FE="-plugin-path $FRONTEND_KIT/lib/swift/host/plugins")
    echo "== compile samples against $INSTALLED (the app's compiler: $("$FRONTEND_KIT/bin/swift-frontend" -version 2>&1 | head -1))"
  else
    echo "== compile samples against $INSTALLED (the app's compiler is unavailable: $KIT_REASON; Xcode $(xcrun -f swift-frontend 2>/dev/null | sed 's|.*/Xcode[^/]*/|Xcode/|') instead)"
  fi
  for sample in app macros; do
    if "${NO_SECRETS[@]}" ${KIT_ENV[@]+"${KIT_ENV[@]}"} SDKDIR="$INSTALLED" SDK_VER="$SDK_VERSION" "$REPO/Scripts/dryrun.sh" ios "$sample" "$OUT/compile-$sample" cold > "$OUT/compile-$sample.log" 2>&1; then
      echo "compile $sample: ok"
    else
      # The compiler's error lines (and their notes) first, then a tail without the `time -l` stats; the full log stays in $OUT.
      echo "compile $sample: FAIL"; python3 -I "$REPO/Toolchain/sdk-index/diagnostics.py" "$OUT/compile-$sample.log"; DIFF=1
    fi
  done
  # Which compiler wrote the SDK's swiftinterfaces vs the app's pinned one, and which compiler the compiles above used.
  if [ -n "${TOOLCHAIN_REPORT:-}" ]; then
    python3 -I "$REPO/Toolchain/sdk-index/toolchain_check.py" --sdk-dir "$INSTALLED" \
      --build-args "$REPO/Sources/EditRunKit/BuildArgs.swift" --out "$TOOLCHAIN_REPORT" \
      --verifier "$VERIFIER" --verifier-reason "$KIT_REASON" || echo "toolchain check failed"
  fi
fi
echo "VERIFY RESULT: $([ "$DIFF" = 0 ] && echo pass || echo fail)"

[ -n "$XIP_URL" ] && STATS=""
python3 -I - "$STATS" "$OUT/.time.txt" "$START" "$END" <<'PY'
import json, re, sys
stats = json.load(open(sys.argv[1])) if sys.argv[1] else {'requests': '-', 'statuses': '-', 'with_cookie': '-', 'bytes_served': 0}
time_txt = open(sys.argv[2]).read()
peak = re.search(r"(\d+)\s+peak memory footprint", time_txt)
rss = re.search(r"(\d+)\s+maximum resident set size", time_txt)
env = __import__('os').environ
print(f"profile={env.get('PROFILE', 'device')} concurrency={env.get('CONCURRENCY', '-')} window_mb={env.get('WINDOW_MB', '-')} requests={stats['requests']} statuses={stats['statuses']} with_cookie={stats['with_cookie']}")
print(f"served={stats['bytes_served'] / 1e6:.1f} MB wall={float(sys.argv[4]) - float(sys.argv[3]):.1f} s "
      f"peak_footprint={int(peak.group(1)) / 1e6 if peak else 0:.1f} MB max_rss={int(rss.group(1)) / 1e6 if rss else 0:.1f} MB")
PY
exit "$DIFF"
