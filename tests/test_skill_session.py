import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1] / "skill" / "niuma-app"
spec = importlib.util.spec_from_file_location("session", ROOT / "scripts/start_task.py")
session = importlib.util.module_from_spec(spec)
spec.loader.exec_module(session)


class SessionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.cache = self.base / "cache"
        self.repo = self.base / "repo"
        self.skill = self.repo / "skill/niuma-app"
        shutil.copytree(ROOT, self.skill)
        self.git("init", "-b", "main")
        self.commit("one")
        self.local = self.base / "installed"
        shutil.copytree(self.skill, self.local)

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.repo, check=True, capture_output=True)

    def commit(self, msg):
        self.git("add", ".")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", msg)

    def start(self, task=None, offline=False):
        remote = self.base / "missing" if offline else self.repo
        with patch.object(session, "REMOTE", remote.as_uri()):
            return session.start(self.local, self.cache, task)

    def test_update_pin_and_offline(self):
        first = self.start()
        self.assertEqual(first["status"], "synced")
        for filename in ("workflow.md", "scripts/phk.py"):
            (self.skill / filename).write_text("new " + filename)
        self.commit("two")
        second = self.start()
        self.assertNotEqual(second["revision"], first["revision"])
        self.assertEqual(Path(second["packer"]).read_text(), "new scripts/phk.py")
        with patch.object(session, "fetch_tree", side_effect=AssertionError("unexpected network")):
            resumed = self.start(first["task_id"])
        self.assertEqual(resumed["skill_dir"], first["skill_dir"])
        self.assertNotEqual(Path(first["workflow"]).read_text(), Path(second["workflow"]).read_text())
        self.assertNotEqual(Path(first["packer"]).read_bytes(), Path(second["packer"]).read_bytes())
        self.assertEqual(self.start()["status"], "current")
        cached = self.start(offline=True)
        self.assertEqual(cached["status"], "offline")
        self.assertEqual(cached["skill_dir"], second["skill_dir"])

    def test_first_start_offline_then_online(self):
        first = self.start(offline=True)
        self.assertEqual(first["status"], "offline")
        self.assertEqual(Path(first["packer"]).read_bytes(), (self.local / "scripts/phk.py").read_bytes())
        self.assertEqual(self.start()["revision"], first["revision"])

    def test_unknown_pin_is_not_reassigned(self):
        with self.assertRaisesRegex(FileNotFoundError, "Unknown task"):
            self.start(str(uuid4()))

    def test_unrelated_market_change_keeps_snapshot(self):
        first = self.start()
        (self.repo / "catalog.json").write_text("{}")
        self.commit("catalog update")
        second = self.start()
        self.assertEqual(second["status"], "current")
        self.assertEqual(second["skill_dir"], first["skill_dir"])

    def test_incomplete_release_preserves_cache(self):
        first = self.start()
        (self.skill / "scripts/phk.py").unlink()
        self.commit("incomplete")
        result = self.start()
        self.assertEqual(result["status"], "offline")
        self.assertEqual(result["revision"], first["revision"])


if __name__ == "__main__":
    unittest.main()
