# SPDX-License-Identifier: Apache-2.0
"""Scripts/write-ouroboros-manifest.py against a throwaway git repo.

usage: python3 -I -m unittest discover -s Scripts/tests -p 'test_write_ouroboros_manifest.py'
"""
import importlib.util
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "write-ouroboros-manifest.py"
SPEC = importlib.util.spec_from_file_location("write_ouroboros_manifest", SCRIPT)
wom = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(wom)

# Commits in the temp repo carry their own identity: the test never reads or writes any git config.
GIT_ENV = {**os.environ, "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
           "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.invalid",
           "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull}
REPO_ENV = {"OUROBOROS_REPO": "example/app", "OUROBOROS_BASE_BRANCH": "develop"}


def git(repo: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True,
                          env=GIT_ENV).stdout.strip()


class WriteManifest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = Path(self.tmp.name)
        self.repo = base / "repo"
        self.sources = self.repo / "App"
        self.files = {"List/Item.swift": "struct Item {}\n", "Map/MapView.swift": "struct MapView {}\n",
                      "Root.swift": "struct Root {}\n"}
        for rel, text in self.files.items():
            path = self.sources / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        (self.repo / "README.md").write_text("readme\n")
        git(base, "init", "-q", "-b", "develop", str(self.repo))
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "init")
        # What bundle-ouroboros.sh leaves: each editable file copied flat into OuroborosSources.
        self.bundle = base / "Bundle" / "OuroborosSources"
        self.bundle.mkdir(parents=True)
        for rel in self.files:
            shutil.copy(self.sources / rel, self.bundle / Path(rel).name)

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, env=None, sources=None) -> tuple[int, str]:
        argv = [str(sources or self.sources), str(self.bundle), *[str(self.sources / rel) for rel in sorted(self.files)]]
        errors = io.StringIO()
        with redirect_stderr(errors):
            code = wom.main(argv, REPO_ENV if env is None else env)
        return code, errors.getvalue()

    @property
    def manifest(self) -> Path:
        return self.bundle / "manifest.json"

    def test_writes_repo_base_commit_and_each_files_repo_path(self):
        code, errors = self.run_script()

        self.assertEqual(code, 0, errors)
        self.assertEqual(json.loads(self.manifest.read_text()), {
            "schema": 1, "repo": "example/app", "baseBranch": "develop",
            "baseCommit": git(self.repo, "rev-parse", "HEAD"), "sourcesRoot": "App",
            "paths": {"Item.swift": "App/List/Item.swift", "MapView.swift": "App/Map/MapView.swift",
                      "Root.swift": "App/Root.swift"}})

    def test_no_repo_setting_writes_no_manifest(self):
        code, errors = self.run_script(env={})

        self.assertEqual(code, 0, errors)
        self.assertFalse(self.manifest.exists())

    def test_a_modified_tracked_file_is_refused(self):
        (self.repo / "README.md").write_text("changed\n")

        code, errors = self.run_script()

        self.assertNotEqual(code, 0)
        self.assertIn("uncommitted", errors)
        self.assertFalse(self.manifest.exists())

    def test_an_untracked_file_is_refused(self):
        (self.sources / "New.swift").write_text("struct New {}\n")

        code, errors = self.run_script()

        self.assertNotEqual(code, 0)
        self.assertIn("uncommitted", errors)
        self.assertFalse(self.manifest.exists())

    def test_an_invalid_owner_and_name_is_refused(self):
        for repo in ["app", "a/b/c", "../x", "owner/na me", "owner/..", "-owner/name", "owner/"]:
            with self.subTest(repo=repo):
                code, errors = self.run_script(env={**REPO_ENV, "OUROBOROS_REPO": repo})

                self.assertNotEqual(code, 0)
                self.assertIn("OUROBOROS_REPO", errors)
                self.assertFalse(self.manifest.exists())

    def test_a_missing_or_invalid_base_branch_is_refused(self):
        for branch in ["", "has space", "a..b", "-x", "ends/"]:
            with self.subTest(branch=branch):
                code, errors = self.run_script(env={**REPO_ENV, "OUROBOROS_BASE_BRANCH": branch})

                self.assertNotEqual(code, 0)
                self.assertIn("OUROBOROS_BASE_BRANCH", errors)
                self.assertFalse(self.manifest.exists())

    def test_a_bundled_copy_that_differs_from_the_commit_is_refused(self):
        (self.bundle / "Item.swift").write_text("struct Item { let changed = true }\n")

        code, errors = self.run_script()

        self.assertNotEqual(code, 0)
        self.assertIn("App/List/Item.swift", errors)
        self.assertFalse(self.manifest.exists())

    def test_an_ignored_file_that_was_never_committed_is_refused(self):
        (self.repo / ".gitignore").write_text("Ignored.swift\n")
        git(self.repo, "add", ".gitignore")
        git(self.repo, "commit", "-q", "-m", "ignore")
        (self.sources / "Ignored.swift").write_text("struct Ignored {}\n")
        shutil.copy(self.sources / "Ignored.swift", self.bundle / "Ignored.swift")
        self.files["Ignored.swift"] = "struct Ignored {}\n"

        code, errors = self.run_script()

        self.assertNotEqual(code, 0)
        self.assertIn("App/Ignored.swift", errors)
        self.assertFalse(self.manifest.exists())

    def test_a_sources_folder_outside_a_git_repo_is_refused(self):
        outside = Path(self.tmp.name) / "outside"
        shutil.copytree(self.sources, outside)

        code, errors = self.run_script(sources=outside)

        self.assertNotEqual(code, 0)
        self.assertFalse(self.manifest.exists())


if __name__ == "__main__":
    unittest.main()
