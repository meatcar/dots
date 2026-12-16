import fcntl
import signal
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import dedup


class DedupTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (self.root / "CACHEDIR.TAG").write_text(
            "Signature: 8a477f597d28d172789f06886806bc55\n"
        )
        self.enterContext(patch.object(dedup, "AC", self.root / "online"))
        dedup.AC.write_text("1")
        self.disk = SimpleNamespace(free=20 * dedup.GIB)
        self.enterContext(
            patch.object(dedup.shutil, "disk_usage", return_value=self.disk)
        )
        (self.root / "total_bytes").write_text(str(3 * dedup.GIB))
        (self.root / "bytes_may_use").write_text("0")
        for key in ("bytes_used", "bytes_reserved", "bytes_pinned", "bytes_readonly"):
            (self.root / key).write_text(str(dedup.GIB // 4))

    def test_space_limits(self):
        self.assertIsNone(dedup.stop_reason(self.root, self.root))
        self.disk.free -= 1
        self.assertIn("disk", dedup.stop_reason(self.root, self.root))
        self.disk.free += 1
        (self.root / "bytes_pinned").write_text(str(dedup.GIB // 4 + 1))
        self.assertIn("metadata", dedup.stop_reason(self.root, self.root))

    def test_outstanding_metadata_reservations(self):
        (self.root / "total_bytes").write_text(str(4 * dedup.GIB))
        reservations = self.root / "bytes_may_use"
        reservations.write_text(str(dedup.GIB))
        self.assertIsNone(dedup.stop_reason(self.root, self.root))
        reservations.write_text(str(dedup.GIB + 1))
        self.assertIn("metadata", dedup.stop_reason(self.root, self.root))

    @patch.object(subprocess, "Popen")
    def test_skip_on_battery(self, popen):
        dedup.AC.write_text("0")
        self.assertFalse(dedup.dedup("unused", self.root, self.root / "db", self.root))
        popen.assert_not_called()

    @patch.object(subprocess, "Popen")
    def test_interrupt_on_unplug_or_sensor_failure(self, popen):
        for reason in ("on battery", OSError("sensor unavailable")):
            with (
                self.subTest(reason=reason),
                patch.object(dedup, "stop_reason", side_effect=[None, reason]),
            ):
                process = popen.return_value.__enter__.return_value
                process.reset_mock()
                process.poll.return_value = None
                process.wait.side_effect = [subprocess.TimeoutExpired("test", 5), 0]
                args = ("unused", self.root, self.root / "db", self.root)
                if isinstance(reason, OSError):
                    self.assertRaises(OSError, dedup.dedup, *args)
                else:
                    self.assertFalse(dedup.dedup(*args))
                process.send_signal.assert_called_once_with(signal.SIGINT)
                self.assertEqual(process.wait.call_count, 2)

    @patch.object(dedup, "filesystem_id")
    @patch.object(dedup, "dedup")
    def test_lock_and_stop_before_second_tree(self, run, _fsid):
        self.enterContext(
            patch.object(dedup, "TARGETS", {"one": self.root, "two": self.root})
        )
        with (self.root / "lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            dedup.main("unused", self.root)
            run.assert_not_called()
        run.return_value = False
        dedup.main("unused", self.root)
        run.assert_called_once()
