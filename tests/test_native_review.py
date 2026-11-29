import io
from hashlib import sha256
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sdk"))
from review import check_window


class SignedInventoryTests(unittest.TestCase):
    def test_changed_or_incomplete_window_file_is_rejected_before_signing(self):
        entry = dict(path="Resources/report", size=6, sha256=sha256(b"report").hexdigest())
        for data, message in [(b"edited", "digest mismatch"), (b"short", "Truncated")]:
            with self.subTest(data=data), tempfile.TemporaryDirectory() as stage:
                with self.assertRaisesRegex(ValueError, message):
                    check_window(io.BytesIO(data), {"files": [entry]}, Path(stage) / "Test.app")

    def test_inventory_directory_is_confined_to_app_contents(self):
        entry = dict(path="../outside", size=1, sha256=sha256(b"x").hexdigest())
        with tempfile.TemporaryDirectory() as stage:
            with self.assertRaisesRegex(ValueError, "Invalid inventory entry"):
                check_window(io.BytesIO(b"x"), {"files": [entry]}, Path(stage) / "Test.app")
