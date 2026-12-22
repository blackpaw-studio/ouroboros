#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Screenshots of the pull request UI, from the Ouroboros Demo's DEBUG-only `-ouroboros-pr-demo <scene>` scenes: a sample
# offer for example/app, a token in memory only, and a client whose every request fails as offline, so nothing reaches
# GitHub. Each scene in light, dark and the largest text size. Scenes: row (Settings with Open pull request), confirm,
# token (asks for one), result, error, outdated (Settings with edits an app update left undiffable). Writes
# $SHOTS_DIR/<scene>-<look>.png. The simulator is created here and deleted on exit, pass or fail.
#
# usage: sim-demo-pr-screens.sh [scene ...]   (build first, as for sim-demo-e2e.sh)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DERIVED=${DERIVED:-$ROOT/work/build/demo-sim}
APP="$DERIVED/Build/Products/Debug-iphonesimulator/OuroborosDemo.app"
BUNDLE=studio.blackpaw.ouroborosdemo
OUT=${SHOTS_DIR:-$ROOT/work/dist/pr-shots}
DEVICE_TYPE=${DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro}
SETTLE=${SETTLE:-7}
SCENES=(row confirm token result error outdated)
[[ $# -gt 0 ]] && SCENES=("$@")

[[ -d $APP ]] || { echo "no app at $APP: build it first (see the header of $0)" >&2; exit 1; }
RUNTIME=$(xcrun simctl list runtimes -j | python3 -I -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")]
print(max(ios, key=lambda r: [int(p) for p in r["version"].split(".")])["identifier"] if ios else "")')
[[ -n $RUNTIME ]] || { echo "no iOS simulator runtime" >&2; exit 1; }

UDID=$(xcrun simctl create "ouroboros-pr-shots-$$" "$DEVICE_TYPE" "$RUNTIME")
cleanup() {
  xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
  xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
}
trap cleanup EXIT
echo "simulator $UDID ($RUNTIME)"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
mkdir -p "$OUT"
for scene in "${SCENES[@]}"; do
  for look in "light large" "dark large" "light accessibility-extra-extra-extra-large"; do
    read -r appearance size <<<"$look"
    xcrun simctl ui "$UDID" appearance "$appearance" >/dev/null
    xcrun simctl ui "$UDID" content_size "$size" >/dev/null
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    xcrun simctl launch "$UDID" "$BUNDLE" -ouroboros-pr-demo "$scene" >/dev/null
    sleep "$SETTLE"
    tag=$appearance; [[ $size == large ]] || tag=$appearance-ax5
    xcrun simctl io "$UDID" screenshot "$OUT/$scene-$tag.png" >/dev/null 2>&1
    echo "$OUT/$scene-$tag.png"
  done
done
