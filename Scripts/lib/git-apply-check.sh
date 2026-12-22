# shellcheck shell=bash
# SPDX-License-Identifier: Apache-2.0
# git_apply_check <folder> <patch>: `git apply --check` in <folder>, treated as a plain folder even inside a repo, and
# only a pass when every file the patch names was checked. (Inside a repo, git apply skips paths it thinks are outside
# the current directory and still exits 0, so a bare check there proves nothing.)
git_apply_check() {
  local dir patch=$2 out want got
  dir=$(cd "$1" && pwd -P)
  out=$(cd "$dir" && GIT_CEILING_DIRECTORIES=$(dirname "$dir") git apply --check -v "$patch" 2>&1) \
    || { printf '%s\n' "$out" >&2; return 1; }
  want=$(grep -c '^diff --git ' "$patch" || true)
  got=$(grep -c '^Checking patch ' <<<"$out" || true)
  ((want > 0 && got == want)) || { printf 'git apply checked %s of %s files\n%s\n' "$got" "$want" "$out" >&2; return 1; }
}
