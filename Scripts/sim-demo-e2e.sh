#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Ouroboros Demo E2E on a simulator of its own.
#   1. -ouroboros-e2e: a scripted agent (no network, no key) edits the app through the real AgentChat, compiler,
#      signer and loader: a red title and a reset button, an edit that doesn't compile and its fix, then 10 more edits,
#      with the saved counter checked after each. The app judges the run (OuroborosE2EVerdict) into verdict.json.
#   2. Relaunch: the last good edit must come back on screen.
#   3. The shared diff must apply to the bundled sources (git apply --check).
#   4. Revert: the bundled view must come back, and stay after another relaunch.
#   Also: the bundle carries OuroborosSources/, no @main file and no pull request manifest, and the run's verdict says
#   no pull request was offered (the demo has no repo).
# Results and screenshots go to $OUT. The simulator is created here and deleted on exit, pass or fail.
#
# usage: sim-demo-e2e.sh   (build first, after Scripts/setup.sh and `xcodegen generate` in Demo/:
#   heavy xcodebuild -project Demo/OuroborosDemo.xcodeproj -scheme OuroborosDemo -sdk iphonesimulator \
#     -destination 'generic/platform=iOS Simulator' -derivedDataPath work/build/demo-sim build)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$ROOT/work/build/e2e-out}
DERIVED=${DERIVED:-$ROOT/work/build/demo-sim}
APP="$DERIVED/Build/Products/Debug-iphonesimulator/OuroborosDemo.app"
BUNDLE=studio.blackpaw.ouroborosdemo
DEVICE_TYPE=${DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro}
MAX_WAIT_SECONDS=${MAX_WAIT_SECONDS:-900}

fail() { echo "OUROBOROS E2E FAIL: $*"; exit 2; }

[[ -d $APP ]] || { echo "no app at $APP: build it first (see the header of $0)" >&2; exit 1; }
[[ -d $APP/OuroborosSources ]] || fail "the bundle has no OuroborosSources/"
[[ ! -e $APP/OuroborosSources/App.swift ]] || fail "the bundle's editable sources include App.swift"
if grep -lEq '^[[:space:]]*@main([^[:alnum:]_]|$)' "$APP"/OuroborosSources/*.swift; then
  fail "an editable source in the bundle has @main"
fi
[[ ! -e $APP/OuroborosSources/manifest.json ]] || fail "the demo bundles a pull request manifest (it has no repo)"
source "$ROOT/Scripts/lib/git-apply-check.sh"

RUNTIME=$(xcrun simctl list runtimes -j | python3 -I -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")]
print(max(ios, key=lambda r: [int(p) for p in r["version"].split(".")])["identifier"] if ios else "")')
[[ -n $RUNTIME ]] || { echo "no iOS simulator runtime" >&2; exit 1; }

UDID=$(xcrun simctl create "ouroboros-e2e-$$" "$DEVICE_TYPE" "$RUNTIME")
cleanup() {
  xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
  xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
}
trap cleanup EXIT
echo "simulator $UDID ($RUNTIME)"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
e2e="$data/Documents/ouroboros-e2e"
rm -rf "$OUT"; mkdir -p "$OUT"

# run_mode <launch argument> <marker> <screenshot name>: a fresh launch in that mode, waited out, then a screenshot.
run_mode() {
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
  rm -rf "$e2e"
  xcrun simctl launch "$UDID" "$BUNDLE" "$1" >/dev/null
  local waited=0
  until [[ -f $e2e/$2 ]]; do
    ((waited < MAX_WAIT_SECONDS)) || fail "$1: $2 never appeared after ${MAX_WAIT_SECONDS}s (crash or hang)"
    sleep 1; waited=$((waited + 1))
  done
  xcrun simctl io "$UDID" screenshot "$OUT/$3" >/dev/null 2>&1
  cp -R "$e2e/." "$OUT/${1#-}/"
}

json() { python3 -I -c 'import json, sys; v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."): v = v.get(k)  # JSONEncoder leaves out nil keys
print("null" if v is None else str(v).lower() if isinstance(v, bool) else v)' "$@"; }

# 1. The scripted edits.
mkdir -p "$OUT/ouroboros-e2e" "$OUT/ouroboros-e2e-report" "$OUT/ouroboros-e2e-revert"
run_mode -ouroboros-e2e DONE 1-after-edits.png
python3 -I - "$OUT/ouroboros-e2e" <<'PY'
import json, os, sys
out = sys.argv[1]
verdict = json.load(open(os.path.join(out, "verdict.json")))
result = json.load(open(os.path.join(out, "result.json"))) if os.path.exists(os.path.join(out, "result.json")) else {"edits": []}
for i, e in enumerate(result["edits"], 1):
    ms = f'{e["totalMs"]:.0f} ms' if e.get("totalMs") is not None else "-"
    print(f'{i:>2} {e["kind"]:7} {e["result"]:11} screen={e.get("screenEdit")} saved={e["storedValue"]} diagnostics={e["diagnosticCount"]} {ms}'
          + (f' ({e["message"]})' if e.get("message") else ""))
lo, hi = verdict.get("minMs"), verdict.get("maxMs")
print(f'edits on screen={verdict["buildsOnScreen"]} last edit={verdict.get("lastEdit")} build-to-screen '
      f'{lo and round(lo)}-{hi and round(hi)} ms peak footprint={verdict["peakFootprintMB"]:.0f} MB backend requests={verdict["backendRequests"]}')
if not verdict["passed"]:
    print("verdict: " + "; ".join(verdict["failures"]))
    sys.exit(2)
PY
last=$(json "$OUT/ouroboros-e2e/verdict.json" lastEdit)
[[ $(json "$OUT/ouroboros-e2e/verdict.json" pullRequestOffered) == false ]] || fail "the demo offers a pull request"
echo "pull request: not offered (no manifest)"

# 2. Relaunch: the last good edit comes back.
run_mode -ouroboros-e2e-report REPORTED 2-relaunch.png
shown=$(json "$OUT/ouroboros-e2e-report/report.json" screenEdit)
[[ $shown == "$last" ]] || fail "after a relaunch the screen shows edit $shown, not the last good edit $last"
echo "relaunch: edit $shown is back on screen"

# 3. The shared diff applies to the bundled sources.
[[ -s $OUT/ouroboros-e2e-report/edits.diff ]] || fail "no shared diff after the edits"
mkdir -p "$OUT/apply"
cp "$APP"/OuroborosSources/*.swift "$OUT/apply/"
git_apply_check "$OUT/apply" "$OUT/ouroboros-e2e-report/edits.diff" || fail "the shared diff doesn't apply to the bundled sources"
echo "diff: applies to the bundled sources ($(grep -c '^+++ ' "$OUT/ouroboros-e2e-report/edits.diff") file(s))"

# 4. Revert brings the bundled view back, and it stays after a relaunch.
mv "$OUT/ouroboros-e2e-report" "$OUT/ouroboros-e2e-report-relaunch"
mkdir -p "$OUT/ouroboros-e2e-report"
run_mode -ouroboros-e2e-revert REVERTED 3-revert.png
[[ $(json "$OUT/ouroboros-e2e-revert/revert.json" screenEdit) == null ]] || fail "after Revert an edit is still on screen"
[[ $(json "$OUT/ouroboros-e2e-revert/revert.json" workingCopyMatchesBundled) == true ]] || fail "after Revert the working copy isn't the bundled sources"
run_mode -ouroboros-e2e-report REPORTED 4-after-revert-relaunch.png
[[ $(json "$OUT/ouroboros-e2e-report/report.json" screenEdit) == null ]] || fail "after Revert and a relaunch an edit came back"
echo "revert: the bundled view is back and stays after a relaunch"

echo "OUROBOROS E2E PASS ($OUT)"
