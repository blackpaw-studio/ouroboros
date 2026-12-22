#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Xcode build phase for an app that uses Ouroboros: copies what the on-device compiler needs into the app bundle.
#   Resources/OuroborosSources/  the app's Swift files, flat, minus any file with `@main` and any SE_EXCLUDE
#                                  pattern (the working copy's seed)
#   Resources/OuroborosInterfaces/ the .swiftinterface of each SE_FRAMEWORKS module (no .swiftmodule binaries: the
#                                  phone's compiler is another Swift version), plus the SE_CLANG_MODULES module maps
#   Resources/ResourceDir/         the compiler's resource dir (plus libclang_rt.iossim.a on simulator builds)
#   Resources/SDKIndex/            the pinned SDK indexes (what the SDK download fetches)
#   Resources/SDK/iphonesimulator/ the simulator SDK slice, on simulator builds only (a phone downloads or imports one)
#   Frameworks/*.dylib             the in-process plugin server and the macro plugins, signed with the app's identity
#
# usage (build phase): "${PROJECT_DIR}/<Ouroboros checkout>/Scripts/bundle-ouroboros.sh" [<sources folder>]
#   The sources folder defaults to $OUROBOROS_SOURCES, else ${SRCROOT}/Sources.
# Optional, for an app whose edits compile against its own frameworks (EditCompileOptions):
#   SE_EXCLUDE        a file of patterns, one per line (`#` comments), relative to the sources folder; a matching file
#                     stays compiled into the app and out of the editable set. `*` also matches `/` (Intents/*).
#   SE_FRAMEWORKS     module names, space separated: a framework in BUILT_PRODUCTS_DIR (its interface, module map and
#                     headers) or a bare X.swiftmodule there (a static package such as GRDB). Each needs Build Libraries
#                     for Distribution, or it has no interface.
#   SE_CLANG_MODULES  folders holding a module.modulemap and its headers (GRDB's GRDBSQLite), space separated; each is
#                     copied as OuroborosInterfaces/<folder name>/, where the compiler finds it from the one -I.
#   SE_SDK_SLICE      the simulator SDK slice a simulator build bundles (default $OUROBOROS_INPUTS/slice/iphonesimulator),
#                     for an app whose edits import frameworks the default slice leaves out.
# Optional, for an app whose edits can open a pull request (write-ouroboros-manifest.py):
#   OUROBOROS_REPO         the app's GitHub repo, <owner>/<name>. Set, it writes OuroborosSources/manifest.json (the
#                          base commit and each file's repo path) and refuses a tree with uncommitted changes.
#   OUROBOROS_BASE_BRANCH  the branch a pull request targets (e.g. develop); needed with OUROBOROS_REPO.
# Inputs (resource-dir, macro-plugins, slice) come from $OUROBOROS_INPUTS, default <repo>/work/dist. Scripts/setup.sh
# makes them.
# Refuses to write through a symlinked output folder, so a linked build input in another checkout is never touched.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIST=${OUROBOROS_INPUTS:-$ROOT/work/dist}
SOURCES="${1:-${OUROBOROS_SOURCES:-${SRCROOT:?}/Sources}}"
DEST="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}"
FW="${TARGET_BUILD_DIR:?}/${FRAMEWORKS_FOLDER_PATH:?}"
IS_SIM=0; [[ ${PLATFORM_NAME:-} == iphonesimulator ]] && IS_SIM=1

source "$ROOT/Scripts/lib/refuse-symlinked-output.sh"
refuse_symlinked_output "$ROOT" "$DEST" "$FW" "$DEST/OuroborosSources" "$DEST/OuroborosInterfaces" "$DEST/ResourceDir" \
  "$DEST/SDKIndex" "$DEST/SDK"

[[ -d $SOURCES ]] || { echo "error: no sources folder at $SOURCES" >&2; exit 1; }
PLUGINS="$DIST/macro-plugins/$( ((IS_SIM)) && echo sim || echo ios)"
[[ -f $PLUGINS/libSwiftInProcPluginServer.dylib ]] || { echo "error: run Scripts/setup.sh first ($PLUGINS)" >&2; exit 1; }
[[ -d $DIST/resource-dir ]] || { echo "error: no $DIST/resource-dir (run Scripts/setup.sh first)" >&2; exit 1; }

# The exclusion patterns, blank lines and comments dropped.
EXCLUDES=()
if [[ -n ${SE_EXCLUDE:-} ]]; then
  [[ -f $SE_EXCLUDE ]] || { echo "error: SE_EXCLUDE names no file ($SE_EXCLUDE)" >&2; exit 1; }
  while IFS= read -r line || [[ -n $line ]]; do
    line="${line%%#*}"; line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
    [[ -n $line ]] && EXCLUDES+=("$line")
  done < "$SE_EXCLUDE"
fi
excluded() {  # excluded <path relative to the sources folder>
  local pat
  for pat in "${EXCLUDES[@]+"${EXCLUDES[@]}"}"; do
    # shellcheck disable=SC2053  # the pattern is a glob on purpose
    [[ $1 == $pat ]] && return 0
  done
  return 1
}

# The editable sources. The working copy is flat, so two files with one name can't both go in.
OUT="$DEST/OuroborosSources"
rm -rf "$OUT"
mkdir -p "$OUT"
copied=0
skipped=0
bundled_files=()
while IFS= read -r -d '' file; do
  if grep -Eq '^[[:space:]]*@main([^[:alnum:]_]|$)' "$file"; then continue; fi
  if excluded "${file#"$SOURCES"/}"; then skipped=$((skipped + 1)); continue; fi
  name=$(basename "$file")
  [[ ! -e $OUT/$name ]] || { echo "error: two editable files are named $name; rename one" >&2; exit 1; }
  cp "$file" "$OUT/$name"
  bundled_files+=("$file")
  copied=$((copied + 1))
done < <(find "$SOURCES" -type f -name '*.swift' ! -name '.*' -print0 | sort -z)
((copied > 0)) || { echo "error: no editable Swift files in $SOURCES (only @main files?)" >&2; exit 1; }
# The pull request manifest: written only when OUROBOROS_REPO is set; fails the build on a dirty tree.
python3 -I "$ROOT/Scripts/write-ouroboros-manifest.py" "$SOURCES" "$OUT" "${bundled_files[@]}"

# The interfaces edits compile against. Only text interfaces go in: the phone's compiler can't read Xcode's binaries.
IFACES="$DEST/OuroborosInterfaces"
rm -rf "$IFACES"
copy_interfaces() {  # copy_interfaces <from X.swiftmodule folder> <to X.swiftmodule folder>; fails when there is none
  local found=0 iface
  mkdir -p "$2"
  for iface in "$1"/arm64-*.swiftinterface; do   # the public interface only (not .private or .package); arm64 only
    [[ -f $iface && $iface != *.private.swiftinterface && $iface != *.package.swiftinterface ]] || continue
    cp "$iface" "$2/"; found=1
  done
  ((found)) || { echo "error: no .swiftinterface in $1 (build it with BUILD_LIBRARY_FOR_DISTRIBUTION=YES)" >&2; exit 1; }
}
PRODUCTS="${BUILT_PRODUCTS_DIR:-${TARGET_BUILD_DIR:?}}"
for module in ${SE_FRAMEWORKS:-}; do
  if [[ -d $PRODUCTS/$module.framework ]]; then
    src="$PRODUCTS/$module.framework"; dst="$IFACES/$module.framework"
    copy_interfaces "$src/Modules/$module.swiftmodule" "$dst/Modules/$module.swiftmodule"
    [[ -f $src/Modules/module.modulemap ]] && cp "$src/Modules/module.modulemap" "$dst/Modules/"
    [[ -d $src/Headers ]] && cp -R "$src/Headers" "$dst/"
  elif [[ -d $PRODUCTS/$module.swiftmodule ]]; then
    copy_interfaces "$PRODUCTS/$module.swiftmodule" "$IFACES/$module.swiftmodule"
  else
    echo "error: SE_FRAMEWORKS names $module, but $PRODUCTS has no $module.framework or $module.swiftmodule" >&2; exit 1
  fi
done
for folder in ${SE_CLANG_MODULES:-}; do
  [[ -f $folder/module.modulemap ]] || { echo "error: no module.modulemap in $folder (SE_CLANG_MODULES)" >&2; exit 1; }
  dst="$IFACES/$(basename "$folder")"
  mkdir -p "$dst"
  find "$folder" -maxdepth 1 -type f \( -name module.modulemap -o -name '*.h' \) -exec cp {} "$dst/" \;
done

# The compiler's resource dir. Only the runtime library for this platform goes in.
mkdir -p "$DEST/ResourceDir"
rsync -a --delete --exclude 'libclang_rt.*' "$DIST/resource-dir/" "$DEST/ResourceDir/"
cp "$DIST/resource-dir/libclang_rt.ios.a" "$DEST/ResourceDir/"
if ((IS_SIM)); then cp "$DIST/resource-dir/libclang_rt.iossim.a" "$DEST/ResourceDir/"; fi

# The plugin server and macro plugins, as bare dylibs beside the app's frameworks.
mkdir -p "$FW"
rsync -a "$PLUGINS/" "$FW/"
codesign -f -s "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$FW"/*.dylib

# The pinned SDK indexes (SDKCatalog.swift is the one place their names live).
INDEX_NAMES="$(python3 -I "$ROOT/Toolchain/sdk-index/pins.py" resources)"   # fails the build on an unreadable pin
mkdir -p "$DEST/SDKIndex"
rm -f "$DEST/SDKIndex/"*.json
for name in $INDEX_NAMES; do cp "$ROOT/Toolchain/sdk-index/$name.json" "$DEST/SDKIndex/"; done

# The simulator carries its SDK; a phone never carries one.
rm -rf "$DEST/SDK/iphoneos"
if ((IS_SIM)); then
  mkdir -p "$DEST/SDK"
  SLICE=${SE_SDK_SLICE:-$DIST/slice/iphonesimulator}
  [[ -f $SLICE/SDKSettings.json ]] || { echo "error: no SDK slice at $SLICE" >&2; exit 1; }
  rsync -a --delete "$SLICE/" "$DEST/SDK/iphonesimulator/"
else
  rm -rf "$DEST/SDK"
fi
echo "Ouroboros: bundled $copied editable files from $SOURCES ($skipped excluded)"
[[ -z ${SE_FRAMEWORKS:-}${SE_CLANG_MODULES:-} ]] || echo "Ouroboros: interfaces for ${SE_FRAMEWORKS:-} ${SE_CLANG_MODULES:+and $SE_CLANG_MODULES}"
