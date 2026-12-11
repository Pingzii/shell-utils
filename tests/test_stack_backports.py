"""Local Git fixtures for checksum-pinned patches; no external stack install."""

import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "apply_ascend_patches", ROOT / "scripts/apply_ascend_patches.py"
)
patches = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(patches)


@unittest.skipUnless(shutil.which("git"), "Git required")
class StackBackportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        (self.repo / "file.txt").write_text("before\n", encoding="utf-8")
        self.git("add", ".")
        self.git(
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.invalid",
            "commit",
            "-qm",
            "base",
        )
        self.head = self.git("rev-parse", "HEAD").stdout.strip()
        self.patch = self.root / "fix.patch"
        self.patch.write_text(
            "--- a/file.txt\n+++ b/file.txt\n@@ -1 +1 @@\n-before\n+after\n",
            encoding="utf-8",
            newline="\n",
        )
        self.manifest = self.root / "manifest.json"
        self.config = {
            "base_commit": self.head,
            "patches": [
                {
                    "file": self.patch.name,
                    "sha256": hashlib.sha256(self.patch.read_bytes()).hexdigest(),
                    "upstream_commit": "0" * 40,
                }
            ],
        }
        self.save()

    def git(self, *args):
        return subprocess.run(
            ["git", "-C", str(self.repo), *args],
            check=True,
            capture_output=True,
            text=True,
        )

    def save(self):
        self.manifest.write_text(json.dumps(self.config), encoding="utf-8")

    def test_patch_applies_once_and_preserves_unrelated_work(self):
        (self.repo / "notes.txt").write_text("keep", encoding="utf-8")
        result = patches.apply(self.repo, self.manifest)
        self.assertEqual(result["patches"][0]["status"], "applied")
        self.assertEqual((self.repo / "file.txt").read_text(), "after\n")
        self.assertEqual(
            patches.apply(self.repo, self.manifest)["patches"][0]["status"],
            "already_applied",
        )
        self.assertEqual((self.repo / "notes.txt").read_text(), "keep")

    def test_wrong_revision_and_checksum_are_rejected_before_writing(self):
        self.config["base_commit"] = "1" * 40
        self.save()
        with self.assertRaisesRegex(ValueError, "unsupported source revision"):
            patches.apply(self.repo, self.manifest)
        self.config["base_commit"] = self.head
        self.config["patches"][0]["sha256"] = "bad"
        self.save()
        with self.assertRaisesRegex(ValueError, "checksum"):
            patches.apply(self.repo, self.manifest)
        self.assertEqual((self.repo / "file.txt").read_text(), "before\n")

    def test_upstream_fix_in_history_does_not_reapply_the_backport(self):
        patches.apply(self.repo, self.manifest)
        self.git("add", "file.txt")
        self.git(
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.invalid",
            "commit",
            "-qm",
            "upstream",
        )
        self.config["patches"][0]["upstream_commit"] = self.git(
            "rev-parse", "HEAD"
        ).stdout.strip()
        self.save()
        self.assertEqual(
            patches.apply(self.repo, self.manifest)["patches"][0]["status"],
            "included_upstream",
        )
        self.assertEqual(self.git("diff").stdout, "")


if __name__ == "__main__":
    unittest.main()
