import base64
import hashlib
import json
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import urllib.parse

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/sync-gitee.py"
APP_ID = "11111111-1111-4111-8111-111111111111"
SPEC = importlib.util.spec_from_file_location("sync_gitee", SCRIPT)
SYNC = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SYNC)


class SyncPlanningTests(unittest.TestCase):
    def plan(self, directory, entry):
        catalog = base64.b64encode(json.dumps({"schema": 1, "entries": [entry]}).encode()).decode()
        (directory / "apps/catalog.json").write_text(json.dumps({"catalog": catalog, "signature": "unchanged"}))
        return subprocess.run([sys.executable, str(SCRIPT), "store", "leoyaobo/ni-ma-store", "--root", str(directory), "--plan-only"], capture_output=True, text=True)

    def test_plan_preserves_package_digest_and_version(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "apps").mkdir()
            name = APP_ID + "-1.phk"
            content = b"signed package bytes"
            (root / "apps" / name).write_bytes(content)
            entry = {"id": APP_ID, "build": 1, "filename": name, "size": len(content), "sha256": hashlib.sha256(content).hexdigest(), "name": {"zh-Hans": "Example"}}
            result = self.plan(root, entry)
            self.assertEqual(result.returncode, 0, result.stderr)
            release = json.loads(result.stdout)[0]
            self.assertEqual(release["tag"], "app-" + APP_ID + "-1")
            self.assertEqual(release["assets"][0]["sha256"], entry["sha256"])

    def test_corrupt_package_is_not_published(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "apps").mkdir()
            name = APP_ID + "-1.phk"
            (root / "apps" / name).write_bytes(b"changed")
            result = self.plan(root, {"id": APP_ID, "build": 1, "filename": name, "size": 7, "sha256": "a" * 64})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("SHA-256 mismatch", result.stderr)

    def test_catalog_path_traversal_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "apps").mkdir()
            result = self.plan(root, {"id": APP_ID, "build": 1, "filename": "../outside.phk", "size": 1, "sha256": "a" * 64})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Unsafe filename", result.stderr)

    def test_gitee_credential_is_in_body_not_url(self):
        requests = []

        def receive(request, timeout):
            requests.append(request)
            return io.BytesIO(b'{"id": 1}')

        with patch.dict(os.environ, {"GITEE_TOKEN": "test-credential"}), patch.object(SYNC.urllib.request, "urlopen", receive):
            result = SYNC.api("https://gitee.com/api/v5/repos/leoyaobo/ni-ma/releases", "POST", {"name": "example"})
        self.assertEqual(result["id"], 1)
        self.assertNotIn("test-credential", requests[0].full_url)
        self.assertEqual(urllib.parse.parse_qs(requests[0].data.decode())["access_token"], ["test-credential"])

    def test_existing_mismatched_attachment_is_not_overwritten(self):
        def remote(url, method="GET", fields=None, file=None):
            self.assertEqual(method, "GET", "Existing immutable attachment must not be overwritten")
            if "/releases/tags/" in url:
                return {"id": 1, "name": "Example", "body": "Mirror", "prerelease": False}
            return [{"name": "example.phk", "id": 2, "browser_download_url": "https://gitee.com/example.phk"}]

        def wrong_bytes(url, destination):
            Path(destination).write_bytes(b"different bytes")

        release = {"tag": "v1", "name": "Example", "body": "Mirror", "prerelease": False,
                   "assets": [{"name": "example.phk", "sha256": "a" * 64, "path": "unused"}]}
        with tempfile.TemporaryDirectory() as temp, patch.object(SYNC, "api", remote), patch.object(SYNC, "download", wrong_bytes):
            with self.assertRaisesRegex(RuntimeError, "refusing overwrite"):
                SYNC.publish("leoyaobo/ni-ma", release, "commit", Path(temp))

    def test_package_upload_streams_file_with_secret_only_on_stdin(self):
        commands = []

        def command(args, **kwargs):
            commands.append((args, kwargs))
            return subprocess.CompletedProcess(args, 0, '{"id": 1}\n--NIMA-UPLOAD-STATS--\n201 7 100 0.07 0.06', '')

        with tempfile.TemporaryDirectory() as temp:
            package = Path(temp) / "example.phk"
            package.write_bytes(b"package")
            with patch.dict(os.environ, {"GITEE_TOKEN": "test-credential"}), patch.object(SYNC.subprocess, "run", command), patch.object(SYNC.urllib.request, "urlopen", return_value=io.BytesIO(b'{"id": 1}')):
                result = SYNC.api("https://gitee.com/api/v5/repos/leoyaobo/ni-ma/releases/1/attach_files", "POST", {}, file=package)
        self.assertEqual(result["id"], 1)
        self.assertEqual(len(commands), 1)
        self.assertEqual(commands[0][0], ["curl", "-q", "--config", "-"])
        self.assertNotIn("test-credential", " ".join(commands[0][0]))
        self.assertIn('form-string = "access_token=test-credential"', commands[0][1]["input"])
        self.assertIn("max-time = 5400", commands[0][1]["input"])

    def test_client_syncs_channel_versions_and_published_event(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "channels").mkdir()
            for channel, tag in [("stable", "v0.1.9"), ("test", "v0.1.8-test")]:
                (root / "channels" / (channel + ".json")).write_text(json.dumps({"manifest": {"release": {"downloadURL": "https://github.com/leoyaobo-bot/NiMa/releases/download/" + tag + "/app.dmg"}}}))
            event = root / "event.json"
            event.write_text(json.dumps({"release": {"tag_name": "v0.2.0"}}))
            with patch.dict(os.environ, {"GITHUB_EVENT_NAME": "release", "GITHUB_EVENT_PATH": str(event)}):
                self.assertEqual(SYNC.channel_tags(root), {"v0.1.9", "v0.1.8-test", "v0.2.0"})

    def test_store_snapshot_excludes_large_git_blobs_and_records_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            (root / "source.txt").write_bytes(b"ok")
            (root / "large.phk").write_bytes(b"large package")
            subprocess.run(["git", "-C", str(root), "add", "."], check=True)
            with patch.object(SYNC, "GIT_FILE_LIMIT", 5):
                files, excluded = SYNC.snapshot_plan(root)
            self.assertEqual(files, {"source.txt": hashlib.sha256(b"ok").hexdigest()})
            self.assertEqual(excluded, [{"path": "large.phk", "size": 13, "sha256": hashlib.sha256(b"large package").hexdigest()}])

    def test_store_snapshot_refuses_unexpected_target_edits(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            (root / "source.txt").write_bytes(b"original")
            manifest = {"files": {"source.txt": hashlib.sha256(b"original").hexdigest()}}
            (root / ".gitee-mirror.json").write_text(json.dumps(manifest))
            subprocess.run(["git", "-C", str(root), "add", "."], check=True)
            SYNC.validate_snapshot(root, manifest)
            (root / "source.txt").write_bytes(b"manual edit")
            with self.assertRaisesRegex(RuntimeError, "outside sync"):
                SYNC.validate_snapshot(root, manifest)

    def test_store_keeps_runtime_binaries_out_of_git_snapshot(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            (root / "runtime.dmg").write_bytes(b"runtime")
            (root / "app.phk").write_bytes(b"package")
            (root / "source.swift").write_bytes(b"source")
            subprocess.run(["git", "-C", str(root), "add", "."], check=True)
            files, excluded = SYNC.snapshot_plan(root)
            self.assertEqual(set(files), {"source.swift"})
            self.assertEqual({item["path"] for item in excluded}, {"runtime.dmg", "app.phk"})


if __name__ == "__main__":
    unittest.main()
