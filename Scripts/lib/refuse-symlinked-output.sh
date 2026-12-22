# shellcheck shell=bash
# SPDX-License-Identifier: Apache-2.0
# Sourced by scripts that delete or write an output path.
# refuse_symlinked_output <root> <path>...: exit 1 if any <path> or any folder above it is a symlink.
# Why: a build input can be a link into another checkout, and an `rm -rf` or write through such a link would damage
# that checkout's real artifacts.
# - A relative <path> is taken from $PWD and made absolute without resolving links; `.` and repeated `/` fold away.
# - A path with a `..` component is refused: collapsing `slice/..` as text hides the link the filesystem follows.
#   Callers that need one build it with `cd <dir> && pwd -P` first.
# - Below <root> every component is checked. Above <root> (where the repo itself lives) nothing is.
# - Paths outside <root> are checked from `/`, but links owned by root (/tmp, /var on macOS) are allowed.
_osy_normalize() {  # absolute form of $1 with no `.` or repeated `/`; `..` is kept (the caller refuses it)
  local p=$1 part out=()
  [[ $p == /* ]] || p=$PWD/$p
  local IFS=/
  for part in $p; do
    case $part in
      ''|.) ;;
      *) out+=("$part") ;;
    esac
  done
  echo "/${out[*]+"${out[*]}"}"   # bash 3.2 calls an empty array unbound
}

refuse_symlinked_output() {
  local root p cur part below_root
  root=$(_osy_normalize "$1"); shift
  for p in "$@"; do
    p=$(_osy_normalize "$p")
    if [[ /$p/ == */../* ]]; then echo "refusing: $p has a '..' component; pass a path without it" >&2; exit 1; fi
    cur=; below_root=0
    [[ $p == "$root" || $p == "$root"/* ]] && below_root=1
    local IFS=/
    # shellcheck disable=SC2206  # split on /
    local parts=($p)
    for part in ${parts[@]+"${parts[@]}"}; do
      [[ -n $part ]] || continue
      cur=$cur/$part
      if (( below_root )) && [[ ${#cur} -le ${#root} ]]; then continue; fi
      [[ -L $cur ]] || continue
      # Outside the repo, a link owned by root is a system link, not one of ours.
      if (( ! below_root )) && [[ $(stat -f %u "$cur") == 0 ]]; then continue; fi
      echo "refusing: $cur is a symlink, so $p would write into another folder" >&2; exit 1
    done
  done
}
