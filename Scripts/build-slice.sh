#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Reproducible SDK-slice producer: trace every sample for both targets, build
# one slice per SDK, report sizes, then prove the slice alone is closed
# (compile + link every sample against it, and check autolink entries resolve).
#
# usage: build-slice.sh [--samples "hello app macros ..."] [--targets "ios sim"] [--out <dir>] [--no-closure]
#   --samples   override the sample list (default: SAMPLES below)
#   --targets   which SDKs to slice: ios, sim or both (default)
#   --out       slice output root (default $OUROBOROS_INPUTS/slice, else work/dist/slice)
#   --trace-root  where the traced builds go (default work/trace)
#   --no-closure  skip the closure + autolink checks
#   --closure-only  skip tracing and slicing; re-run the closure + autolink checks on an existing slice
# env: RESOURCE_DIR overrides the closure check's resource dir (default $OUROBOROS_INPUTS/resource-dir)
#      EXTRA_SWIFT_FLAGS passes through to dryrun.sh (e.g. "-D OMIT_VISION")
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

SAMPLES="hello app macros crossimports frameworks fwprobe selfediting"
INPUTS=${OUROBOROS_INPUTS:-$ROOT/work/dist}
export RESOURCE_DIR=${RESOURCE_DIR:-$INPUTS/resource-dir}
OUT="$INPUTS/slice"
TARGETS="ios sim"
CLOSURE=1
CLOSURE_ONLY=0
TRACE_ROOT="$ROOT/work/trace"
while [ $# -gt 0 ]; do
  case "$1" in
    --samples) SAMPLES=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --targets) TARGETS=$2; shift 2 ;;
    --no-closure) CLOSURE=0; shift ;;
    --closure-only) CLOSURE_ONLY=1; shift ;;
    --trace-root) TRACE_ROOT=$2; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 2 ;;
  esac
done

# shellcheck source=lib/refuse-symlinked-output.sh
source "$(dirname "$0")/lib/refuse-symlinked-output.sh"
refuse_symlinked_output "$ROOT" "$OUT" "$TRACE_ROOT"

# shellcheck disable=SC2034  # read through ${!var}
SDK_FOR_ios=iphoneos
# shellcheck disable=SC2034
SDK_FOR_sim=iphonesimulator
for t in $TARGETS; do [ "$t" = ios ] || [ "$t" = sim ] || { echo "bad target $t" >&2; exit 2; }; done
BASELINE="$ROOT/work/slice-sizes-baseline.json"  # optional, for the size deltas

if [ "$CLOSURE_ONLY" = 0 ]; then
echo "== trace: $SAMPLES"
rm -rf "$TRACE_ROOT"
for t in $TARGETS; do
  for s in $SAMPLES; do
    "$ROOT/Scripts/dryrun.sh" "$t" "$s" "$TRACE_ROOT/$t-$s" cold | tr -d '\n'; echo
  done
done

for t in $TARGETS; do
  var=SDK_FOR_$t; sdk=${!var}
  runs=(); for s in $SAMPLES; do runs+=("$TRACE_ROOT/$t-$s"); done
  echo "== slice $sdk"
  python3 "$ROOT/Scripts/make-sdk-slice.py" "$(xcrun --show-sdk-path --sdk "$sdk")" "$OUT/$sdk" ${runs[@]+"${runs[@]}"}
done

echo "== sizes"
BASELINE_ARGS=(); [ -f "$BASELINE" ] && BASELINE_ARGS=(--baseline "$BASELINE")
for t in $TARGETS; do
  var=SDK_FOR_$t; sdk=${!var}
  python3 "$ROOT/Scripts/slice-sizes.py" "$OUT/$sdk" ${BASELINE_ARGS[@]+"${BASELINE_ARGS[@]}"} \
    --json "$OUT/$sdk.sizes.json" --top 12
done
fi

[ "$CLOSURE" = 1 ] || exit 0
echo "== closure: compile+link every sample against the slice alone"
for t in $TARGETS; do
  var=SDK_FOR_$t; sdk=${!var}
  for s in $SAMPLES; do
    d="$TRACE_ROOT/closure-$t-$s"
    SDKDIR="$OUT/$sdk" RESDIR="$RESOURCE_DIR" RTDIR="$RESOURCE_DIR" \
      "$ROOT/Scripts/dryrun.sh" "$t" "$s" "$d" cold > /dev/null \
      || { echo "CLOSURE FAIL: $t $s" >&2; exit 1; }
    echo "closure ok: $t $s"
    python3 "$ROOT/Scripts/check-autolink.py" "$OUT/$sdk" "$d/$s.o" \
      || { echo "AUTOLINK FAIL: $t $s" >&2; exit 1; }
  done
done
echo "== overlay pairs: import both halves of every cross-import pair left in the slice"
for t in $TARGETS; do
  var=SDK_FOR_$t; sdk=${!var}
  python3 "$ROOT/Scripts/check-overlay-pairs.py" "$OUT/$sdk" "$t" || { echo "OVERLAY PAIRS FAIL: $t" >&2; exit 1; }
done
echo "SLICE OK"
