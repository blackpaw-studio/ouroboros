#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Make the inputs Scripts/bundle-ouroboros.sh copies into an app, which the release can't ship whole:
#   resource-dir/    clang's builtin headers (the release's ClangHeaders.zip) and libclang_rt from your Xcode
#   macro-plugins/   your Xcode's macro plugins, retagged for iOS and the simulator (Apple's: never redistribute them)
#   slice/           a slice of your Xcode's simulator SDK (a phone downloads or imports its own)
#
# usage: Scripts/setup.sh
# env: OUROBOROS_INPUTS (where they go, default <repo>/work/dist; its three folders are deleted and remade)
#      OUROBOROS_CLANG_HEADERS_ZIP (use this local ClangHeaders.zip, unverified, instead of downloading it)
# Needs Xcode 27.2 (select it with xcode-select or DEVELOPER_DIR). Takes about 20–30 minutes (it builds the simulator SDK slice); run it under `heavy` if you have it.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUROBOROS_INPUTS:-$ROOT/work/dist}
XCODE_VERSION=27.2
CLANG_MAJOR=21
CLANG_HEADERS_URL=https://github.com/blackpaw-studio/ouroboros/releases/download/0.1.0/ClangHeaders.zip
CLANG_HEADERS_SHA256=738639e0418c5d7ef8c13e7b2f6a7aa4ba18fdd2e8d1cea932e93a6b3b48e636

die() { echo "error: $*" >&2; exit 1; }

# The plugins and libclang_rt have to match the released compiler.
xcode=$(xcodebuild -version) || die "no Xcode selected"
xcode=${xcode%%$'\n'*}
[[ $xcode == "Xcode $XCODE_VERSION" || $xcode == "Xcode $XCODE_VERSION".* ]] ||
  die "needs Xcode $XCODE_VERSION, but $xcode is selected (xcode-select -s, or DEVELOPER_DIR)"

# shellcheck source=lib/refuse-symlinked-output.sh
source "$ROOT/Scripts/lib/refuse-symlinked-output.sh"
refuse_symlinked_output "$ROOT" "$OUT" "$OUT/resource-dir" "$OUT/macro-plugins" "$OUT/slice"
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
export OUROBOROS_INPUTS=$OUT

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

ZIP=${OUROBOROS_CLANG_HEADERS_ZIP:-}
if [[ -n $ZIP ]]; then
  [[ -f $ZIP ]] || die "OUROBOROS_CLANG_HEADERS_ZIP names no file ($ZIP)"
  echo "== clang headers from $ZIP (not verified)"
else
  ZIP=$TMP/ClangHeaders.zip
  echo "== clang headers: $CLANG_HEADERS_URL"
  curl -fsSL --retry 3 -o "$ZIP" "$CLANG_HEADERS_URL"
  got=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
  [[ $got == "$CLANG_HEADERS_SHA256" ]] || die "ClangHeaders.zip sha256 mismatch: got $got, want $CLANG_HEADERS_SHA256"
fi
entries=$(unzip -Z1 "$ZIP")
if grep -Ev '^clang/(\._include|include/.*)?$' <<<"$entries" >/dev/null || grep -E '(^|/)\.\.(/|$)' <<<"$entries" >/dev/null; then
  die "$ZIP holds something other than clang/include/"
fi
ditto -x -k "$ZIP" "$TMP/headers"

echo "== resource-dir"
CLANG_HEADERS="$TMP/headers/clang/include" CLANG_MAJOR=$CLANG_MAJOR OUT="$OUT/resource-dir" \
  "$ROOT/Scripts/make-resource-dir.sh"
for kind in ios sim; do
  echo "== macro plugins ($kind)"
  "$ROOT/Scripts/retag-plugins.sh" "$kind"
done
echo "== simulator SDK slice"
RESOURCE_DIR="$OUT/resource-dir" "$ROOT/Scripts/build-slice.sh" --targets sim --trace-root "$TMP/trace"
echo "setup done: $OUT"
