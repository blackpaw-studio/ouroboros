#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Writes OuroborosSources/manifest.json, which lets the app open a pull request from its edits.

Called by bundle-ouroboros.sh after it copied the editable sources, with the same file list. It does nothing unless
OUROBOROS_REPO is set (the demo has no repo, so it gets no manifest and no PR button). With it set:
  {"schema": 1, "repo": "<owner>/<name>", "baseBranch": "<OUROBOROS_BASE_BRANCH>", "baseCommit": "<HEAD>",
   "sourcesRoot": "<the sources folder, relative to the repo>", "paths": {"<bundled name>": "<repo-relative path>"}}
It refuses (exit 1, no manifest) a tree with uncommitted or untracked changes, an invalid owner/name or branch, and a
bundled copy whose content isn't the file's content at HEAD, so the manifest always describes what shipped.

usage: write-ouroboros-manifest.py <sources folder> <bundled OuroborosSources folder> <source file>...
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

SCHEMA = 1
MANIFEST_NAME = "manifest.json"
# GitHub's rules: an owner is 1-39 letters, digits or single inner hyphens; a repo name is letters, digits, . _ -.
OWNER = r"[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}"
NAME = r"[A-Za-z0-9._-]{1,100}"
REPO_PATTERN = re.compile(rf"^{OWNER}/{NAME}$")


class ManifestError(Exception):
    pass


def git(repo: Path, *args: str) -> str:
    result = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)
    if result.returncode != 0:
        raise ManifestError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def check_repo(repo: str) -> str:
    name = repo.split("/")[-1] if "/" in repo else ""
    if not REPO_PATTERN.match(repo) or name in (".", ".."):
        raise ManifestError(f"OUROBOROS_REPO must be <owner>/<name> on GitHub, not {repo!r}")
    return repo


def check_branch(top: Path, branch: str) -> str:
    valid = bool(branch) and not branch.startswith("-") and subprocess.run(
        ["git", "-C", str(top), "check-ref-format", "--branch", branch], capture_output=True).returncode == 0
    if not valid or branch.endswith("/"):
        raise ManifestError(f"OUROBOROS_BASE_BRANCH must name a branch, not {branch!r}")
    return branch


def repo_relative(top: Path, path: Path) -> str:
    rel = os.path.relpath(path.resolve(), top)
    if rel == os.pardir or rel.startswith(os.pardir + os.sep) or os.path.isabs(rel):
        raise ManifestError(f"{path} is outside the repository at {top}")
    return "" if rel == os.curdir else Path(rel).as_posix()


def committed_blobs(top: Path, paths: list[str]) -> dict[str, str]:
    """Each path's blob id at HEAD (paths missing from HEAD are left out)."""
    listing = git(top, "ls-tree", "-z", "HEAD", "--", *paths)
    blobs = {}
    for entry in filter(None, listing.split("\0")):
        meta, path = entry.split("\t", 1)
        _mode, kind, blob = meta.split()
        if kind == "blob":
            blobs[path] = blob
    return blobs


def build_manifest(sources: Path, bundled: Path, files: list[Path], repo: str, base_branch: str) -> dict:
    check_repo(repo)
    try:
        top = Path(git(sources, "rev-parse", "--show-toplevel").strip()).resolve()
    except ManifestError as error:
        raise ManifestError(f"{sources} isn't in a git repository, so OUROBOROS_REPO can't be used ({error})")
    check_branch(top, base_branch)
    if git(top, "status", "--porcelain", "--untracked-files=normal").strip():
        raise ManifestError(f"{top} has uncommitted changes; commit them so the build matches a commit")
    sources_root = repo_relative(top, sources)
    paths = {}
    for file in files:
        name = file.name
        if name in paths:
            raise ManifestError(f"two editable files are named {name}")
        paths[name] = repo_relative(top, file)
    blobs = committed_blobs(top, sorted(paths.values()))
    for name, path in sorted(paths.items()):
        shipped = git(top, "hash-object", f"--path={path}", str(bundled / name)).strip()
        if blobs.get(path) != shipped:
            raise ManifestError(f"the bundled {name} isn't {path} as committed at HEAD")
    return {"schema": SCHEMA, "repo": repo, "baseBranch": base_branch,
            "baseCommit": git(top, "rev-parse", "HEAD").strip(), "sourcesRoot": sources_root, "paths": paths}


def write_atomically(path: Path, value: dict) -> None:
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    os.replace(temporary, path)


def main(argv: list[str], env: dict) -> int:
    if len(argv) < 3:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    repo = env.get("OUROBOROS_REPO", "")
    if not repo:
        return 0
    sources, bundled, files = Path(argv[0]), Path(argv[1]), [Path(f) for f in argv[2:]]
    try:
        manifest = build_manifest(sources, bundled, files, repo, env.get("OUROBOROS_BASE_BRANCH", ""))
    except ManifestError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    write_atomically(bundled / MANIFEST_NAME, manifest)
    print(f"Ouroboros: manifest for {repo}@{manifest['baseCommit'][:12]} ({len(files)} files)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], dict(os.environ)))
