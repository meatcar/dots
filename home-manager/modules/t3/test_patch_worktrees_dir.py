import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


def load_module():
    path = Path(__file__).with_name("patch-worktrees-dir.py")
    spec = importlib.util.spec_from_file_location("patch_worktrees_dir", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


mod = load_module()


class PatchWorktreesDirTests(unittest.TestCase):
    def test_skips_when_settings_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings = Path(tmp) / "settings.json"
            msg = mod.patch_settings(settings, "/git/.worktrees")
            self.assertIn("skipped", msg)
            self.assertFalse(settings.exists())

    def test_sets_from_default_and_is_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings = Path(tmp) / "settings.json"
            settings.write_text(
                json.dumps({"branchNamingMode": "semantic"}) + "\n", encoding="utf-8"
            )
            settings.chmod(0o600)

            msg = mod.patch_settings(settings, "/git/.worktrees/")
            self.assertIn("updated", msg)
            self.assertEqual(settings.stat().st_mode & 0o777, 0o600)
            data = json.loads(settings.read_text(encoding="utf-8"))
            self.assertEqual(data["worktreesDirectory"], "/git/.worktrees")
            self.assertEqual(data["branchNamingMode"], "semantic")
            self.assertNotIn("previousWorktreesDirectories", data)

            before_inode = settings.stat().st_ino
            msg2 = mod.patch_settings(settings, "/git/.worktrees")
            self.assertIn("unchanged", msg2)
            self.assertEqual(settings.stat().st_ino, before_inode)

    def test_records_previous_custom_directory_and_deduplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings = Path(tmp) / "settings.json"
            settings.write_text(
                json.dumps(
                    {
                        "worktreesDirectory": "/old/worktrees",
                        "previousWorktreesDirectories": [
                            "/older/worktrees",
                            "/git/.worktrees",
                        ],
                    }
                )
                + "\n",
                encoding="utf-8",
            )

            msg = mod.patch_settings(settings, "/git/.worktrees")
            self.assertIn("updated", msg)
            data = json.loads(settings.read_text(encoding="utf-8"))
            self.assertEqual(data["worktreesDirectory"], "/git/.worktrees")
            self.assertEqual(
                data["previousWorktreesDirectories"],
                ["/older/worktrees", "/old/worktrees"],
            )

    def test_rejects_invalid_paths_and_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings = Path(tmp) / "settings.json"
            settings.write_text("{}\n", encoding="utf-8")

            for bad in ("", "   ", "relative/path", "/"):
                with self.subTest(bad=bad):
                    with self.assertRaises(ValueError):
                        mod.patch_settings(settings, bad)

            settings.write_text("[]\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                mod.patch_settings(settings, "/git/.worktrees")

            settings.write_text(
                json.dumps({"previousWorktreesDirectories": "nope"}) + "\n",
                encoding="utf-8",
            )
            with self.assertRaises(ValueError):
                mod.patch_settings(settings, "/git/.worktrees")

            self.assertEqual(
                mod.main(["--settings", str(settings), "--dir", "/git/.worktrees"]), 1
            )


if __name__ == "__main__":
    unittest.main()
