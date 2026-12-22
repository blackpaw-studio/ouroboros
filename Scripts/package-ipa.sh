#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Package an unsigned device xcarchive as a sideload-ready IPA (SideStore or AltStore Classic): copy the .app into
# Payload/, sign ad hoc inside-out (embedded dylibs/frameworks, then PlugIns/*.appex, then the app), zip, and print
# size + sha256. The store (SideStore or AltStore) re-signs everything with the user's certificate on install.
#
# usage: package-ipa.sh <xcarchive> <out.ipa>
#   APP_NAME (default OuroborosDemo.app) names the .app in the archive; APP_ENTITLEMENTS signs it (none by default);
#   APPEX_ENTITLEMENTS_DIR holds <Name>.entitlements for each PlugIns/<Name>.appex that needs one.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ARCHIVE=${1:?xcarchive}
IPA=${2:?out.ipa}
STAGE="$ROOT/work/dist/ipa-stage"
APP_NAME=${APP_NAME:-OuroborosDemo.app}
APP_ENTITLEMENTS=${APP_ENTITLEMENTS:-}

source "$(dirname "$0")/lib/refuse-symlinked-output.sh"
refuse_symlinked_output "$ROOT" "$STAGE" "$IPA"
rm -rf "$STAGE"; mkdir -p "$STAGE/Payload"
ditto "$ARCHIVE/Products/Applications/$APP_NAME" "$STAGE/Payload/$APP_NAME"
APP="$STAGE/Payload/$APP_NAME"

# Inside-out: nested bundles/dylibs before the app itself.
find "$APP/Frameworks" -maxdepth 1 \( -name '*.dylib' -o -name '*.framework' \) -print0 2>/dev/null |
  xargs -0 -n 16 codesign -f -s - --timestamp=none
for appex in "$APP"/PlugIns/*.appex; do
  [ -d "$appex" ] || continue
  entitlements=${APPEX_ENTITLEMENTS_DIR:+$APPEX_ENTITLEMENTS_DIR/$(basename "$appex" .appex).entitlements}
  if [ -n "$entitlements" ] && [ -f "$entitlements" ]; then
    codesign -f -s - --timestamp=none --entitlements "$entitlements" "$appex"
  else
    codesign -f -s - --timestamp=none "$appex"
  fi
done
if [ -n "$APP_ENTITLEMENTS" ]; then
  codesign -f -s - --timestamp=none --entitlements "$APP_ENTITLEMENTS" "$APP"
else
  codesign -f -s - --timestamp=none "$APP"
fi
codesign --verify --deep --strict "$APP"

rm -f "$IPA"
(cd "$STAGE" && zip -qry -X "$IPA" Payload)
printf 'ipa: %s\nbytes: %s\nsha256: %s\napp: %s\n' "$IPA" "$(stat -f%z "$IPA")" \
  "$(shasum -a 256 "$IPA" | cut -d' ' -f1)" "$(du -sh "$APP" | cut -f1)"
