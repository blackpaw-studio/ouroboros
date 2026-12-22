#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Build an Ouroboros app's sideload-ready device IPA (SideStore or AltStore Classic): xcodegen, unsigned archive, ad-hoc
# package. The demo (Demo/) by default; another app sets the SE_* variables below.
# Output: $SE_DIST/<AppName>-<tag slug>.ipa (AppName = APP_DISPLAY_NAME in SE_PROJECT_DIR/project.yml, spaces removed;
# slug: "+" becomes "-"), plus a .sha file with the build commit. package-ipa.sh prints size and sha256.
# Needs Scripts/setup.sh to have run. With OUROBOROS_LOCAL_BINARIES=1 it also needs Binaries/
# (Scripts/link-local-binaries.sh).
#
# Tags: sN sets version 0.N / build N; vMAJOR.MINOR[.PATCH]+BUILD (v0.1+1) sets 0.1 / build 1.
#
# The app (defaults: the demo's):
#   SE_PROJECT_DIR    the folder with the XcodeGen spec          SE_SPEC        the spec (project.yml)
#   SE_PROJECT        the generated .xcodeproj                   SE_SCHEME      the scheme to archive
#   SE_CONFIGURATION  the build configuration (Release)          SE_APP         the .app in the archive
#   SE_APP_FILE_NAME  the IPA's base name (default: APP_DISPLAY_NAME in SE_PROJECT_DIR/project.yml, spaces removed)
#   SE_BUILD_SETTINGS extra xcodebuild settings, space separated (e.g. BUILD_LIBRARY_FOR_DISTRIBUTION=YES)
#   SE_STRIP          app-relative folders removed before signing (e.g. Watch), space separated; the IPA must not hold them
#   SE_DIST           where the IPA and .sha go (default work/dist)
#   SE_DERIVED        the xcodebuild derived data folder (default work/build/ipa-device)
#   SE_SDK            xcodebuild's -sdk (default iphoneos); empty leaves it to the destination, for an app that embeds a
#                     watchOS app (-sdk applies to every target, so its watchOS frameworks would build for iOS too)
# The IPA check, as app-relative paths, space separated (defaults: the demo's):
#   SE_MUST_HAVE      entries the IPA must hold (an editable source, an interface)
#   SE_MUST_NOT_HAVE  entries it must not (a file kept out of the editable set; the demo's pull request manifest)
#
# usage: build-ipa.sh <tag>   (it queues its archive step under `heavy` itself; run it in the background,
#                       never wrapped in heavy)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TAG=${1:?tag, e.g. v0.1+1}
PROJECT_DIR=${SE_PROJECT_DIR:-$ROOT/Demo}
SPEC=${SE_SPEC:-project.yml}
PROJECT=${SE_PROJECT:-OuroborosDemo.xcodeproj}
SCHEME=${SE_SCHEME:-OuroborosDemo}
CONFIGURATION=${SE_CONFIGURATION:-Release}
APP_BUNDLE=${SE_APP:-OuroborosDemo.app}
DIST=${SE_DIST:-$ROOT/work/dist}
read -r -a BUILD_SETTINGS <<<"${SE_BUILD_SETTINGS:-}"
SDK_ARGS=(-sdk "${SE_SDK-iphoneos}"); [[ -n ${SE_SDK-iphoneos} ]] || SDK_ARGS=()
# shellcheck source=lib/tags.sh
. "$ROOT/Scripts/lib/tags.sh"
APP_NAME_SAFE=${SE_APP_FILE_NAME:-$(app_file_name "$PROJECT_DIR")}
read -r MARKETING BUILD < <(tag_versions "$TAG")   # exits on an unsupported tag (set -e does not see process substitution, so check below)
tag_versions "$TAG" >/dev/null
SLUG=$(tag_slug "$TAG")
ARCHIVE="$ROOT/work/dist/$APP_NAME_SAFE-$SLUG.xcarchive"
IPA="$DIST/$APP_NAME_SAFE-$SLUG.ipa"
LOG="$ROOT/work/ipa-device-archive-$APP_NAME_SAFE-$SLUG.log"
HEAVY=(); command -v heavy >/dev/null && HEAVY=(heavy)

if [[ ${OUROBOROS_LOCAL_BINARIES:-} == 1 && ! -d $ROOT/Binaries/ToolchainKit.xcframework ]]; then
  echo "error: OUROBOROS_LOCAL_BINARIES=1 but Binaries/ is empty; run Scripts/link-local-binaries.sh" >&2; exit 1
fi
(cd "$PROJECT_DIR" && xcodegen generate --spec "$SPEC")
source "$ROOT/Scripts/lib/refuse-symlinked-output.sh"
refuse_symlinked_output "$ROOT" "$ARCHIVE" "$IPA" "$LOG"
rm -rf "$ARCHIVE"
(cd "$PROJECT_DIR" && ${HEAVY[@]+"${HEAVY[@]}"} xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} -destination generic/platform=iOS \
  -derivedDataPath "${SE_DERIVED:-$ROOT/work/build/ipa-device}" -archivePath "$ARCHIVE" \
  archive CODE_SIGNING_ALLOWED=NO \
  MARKETING_VERSION="$MARKETING" CURRENT_PROJECT_VERSION="$BUILD" ${BUILD_SETTINGS[@]+"${BUILD_SETTINGS[@]}"}) > "$LOG" 2>&1 \
  || { tail -30 "$LOG"; exit 1; }
for path in ${SE_STRIP:-}; do
  [[ $path != *..* && $path != /* ]] || { echo "error: SE_STRIP path $path leaves the app" >&2; exit 1; }
  rm -rf "$ARCHIVE/Products/Applications/$APP_BUNDLE/$path"
done
# No entitlements file: Ouroboros runs without increased-memory-limit, and SideStore drops iCloud anyway.
mkdir -p "$DIST"
APP_NAME=$APP_BUNDLE APP_ENTITLEMENTS="" "$ROOT/Scripts/package-ipa.sh" "$ARCHIVE" "$IPA"
"$ROOT/Scripts/check-ipa-signable.sh" "$IPA" || { rm -f "$IPA"; exit 1; }
# Listed once: `unzip | grep -q` would fail under pipefail when grep stops reading early.
ENTRIES=$(unzip -Z1 "$IPA")
APP_DIR="Payload/$APP_BUNDLE"
# The iOS SDK is Apple's to distribute; users download it. A phone build never bundles one.
if grep -E "^$APP_DIR/SDK/" <<<"$ENTRIES" >/dev/null; then
  echo "error: $IPA bundles an SDK; the release IPA must not ship Apple's SDK" >&2
  rm -f "$IPA"; exit 1
fi
for entry in ${SE_MUST_HAVE:-OuroborosSources/ContentView.swift}; do
  grep -Fx "$APP_DIR/$entry" <<<"$ENTRIES" >/dev/null || { echo "error: $IPA has no $entry" >&2; rm -f "$IPA"; exit 1; }
done
for entry in ${SE_MUST_NOT_HAVE:-OuroborosSources/App.swift OuroborosSources/manifest.json}; do
  if grep -Fx "$APP_DIR/$entry" <<<"$ENTRIES" >/dev/null; then
    echo "error: $IPA must not hold $entry" >&2; rm -f "$IPA"; exit 1
  fi
done
for path in ${SE_STRIP:-}; do
  if grep -F "$APP_DIR/$path/" <<<"$ENTRIES" >/dev/null; then
    echo "error: $IPA still holds $path/" >&2; rm -f "$IPA"; exit 1
  fi
done
# Record the build commit next to the IPA; "dirty" if the tree had changes.
commit() { printf '%s %s\n' "$(git -C "$1" rev-parse HEAD)" "$([ -n "$(git -C "$1" status --porcelain)" ] && echo dirty || echo clean)"; }
{
  commit "$ROOT"
  # An app from another repo: its commit too, on a second line.
  app_repo=$(git -C "$PROJECT_DIR" rev-parse --show-toplevel)
  [[ $app_repo == "$(git -C "$ROOT" rev-parse --show-toplevel)" ]] || commit "$PROJECT_DIR"
} > "${IPA%.ipa}.sha"
rm -rf "$ARCHIVE"
