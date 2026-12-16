import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import sync


def git(path: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(path), *args],
        capture_output=True,
        text=True,
        check=True,
    )
    return result.stdout.strip()


def make_git_repo(path: Path, files: dict[str, str] | None = None) -> str:
    subprocess.run(["git", "init", "-q", "-b", "main", str(path)], check=True)
    git(path, "config", "user.name", "Test")
    git(path, "config", "user.email", "test@example.invalid")
    payload = files or {"README.md": "hi\n"}
    for rel, content in payload.items():
        target = path / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")
    git(path, "add", ".")
    git(path, "commit", "-q", "--no-gpg-sign", "-m", "init")
    return git(path, "rev-parse", "HEAD")


class SyncTests(unittest.TestCase):
    def test_ensure_cache_repo_clones_updates_and_tags_cachedir(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            origin = root / "origin.git"
            work = root / "work"
            cache = root / "cache" / "ai-skills"

            subprocess.run(
                ["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True
            )
            make_git_repo(work, {"README.md": "v1\n"})
            git(work, "remote", "add", "origin", str(origin))
            git(work, "push", "-q", "origin", "main")

            cache.mkdir(parents=True)
            (cache / "junk").write_text("stale", encoding="utf-8")

            sync.ensure_cache_repo(cache, str(origin), "main")
            self.assertEqual((cache / "README.md").read_text(encoding="utf-8"), "v1\n")
            self.assertEqual(
                (cache / "CACHEDIR.TAG").read_text(encoding="utf-8"),
                sync.CACHEDIR_TAG_SIGNATURE,
            )

            (work / "README.md").write_text("v2\n", encoding="utf-8")
            git(work, "add", "README.md")
            git(work, "commit", "-q", "--no-gpg-sign", "-m", "v2")
            git(work, "push", "-q", "origin", "main")

            sync.ensure_cache_repo(cache, str(origin), "main")
            self.assertEqual((cache / "README.md").read_text(encoding="utf-8"), "v2\n")
            self.assertEqual(
                (cache / "CACHEDIR.TAG").read_text(encoding="utf-8"),
                sync.CACHEDIR_TAG_SIGNATURE,
            )

    def test_mirror_codex_to_claude_preserves_unmanaged_and_cleans_stale(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            codex_skills = home / ".codex" / "skills"
            for name, body in (("s1", "skill 1"), ("s2", "skill 2")):
                (codex_skills / name).mkdir(parents=True)
                (codex_skills / name / "SKILL.md").write_text(body, encoding="utf-8")

            claude_skills = home / ".claude" / "skills"
            for unmanaged in ("ardia", "cua-driver"):
                (claude_skills / unmanaged).mkdir(parents=True)
                (claude_skills / unmanaged / "SKILL.md").write_text(
                    unmanaged, encoding="utf-8"
                )
            (claude_skills / "s1").symlink_to(codex_skills / "s1")

            sync.mirror_codex_to_claude(home, ["s1", "s2"])

            self.assertFalse((claude_skills / "s1").is_symlink())
            self.assertEqual(
                (claude_skills / "s1" / "SKILL.md").read_text(encoding="utf-8"),
                "skill 1",
            )
            self.assertEqual(
                (claude_skills / "s2" / "SKILL.md").read_text(encoding="utf-8"),
                "skill 2",
            )
            self.assertTrue((claude_skills / "ardia" / "SKILL.md").is_file())
            self.assertTrue((claude_skills / "cua-driver" / "SKILL.md").is_file())
            manifest = home / ".claude" / "ai-skills" / "manifest.json"
            self.assertEqual(stat.S_IMODE(manifest.stat().st_mode), 0o600)

            sync.mirror_codex_to_claude(home, ["s1"])
            self.assertTrue((claude_skills / "s1" / "SKILL.md").is_file())
            self.assertFalse((claude_skills / "s2").exists())
            self.assertTrue((claude_skills / "ardia" / "SKILL.md").is_file())
            self.assertTrue((claude_skills / "cua-driver" / "SKILL.md").is_file())

    def test_sync_local_runs_bun_and_mirrors_only_without_native_claude(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            origin = root / "origin.git"
            work = root / "work"
            home = root / "home"
            cache = root / "cache" / "ai-skills"
            lock_file = root / "state" / "sync.lock"
            bin_dir = root / "bin"
            bun_log = root / "bun-argv.json"

            subprocess.run(
                ["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True
            )
            make_git_repo(work, {"src/cli.ts": "// stub\n"})
            git(work, "remote", "add", "origin", str(origin))
            git(work, "push", "-q", "origin", "main")

            (home / ".claude" / "skills" / "custom").mkdir(parents=True)
            (home / ".claude" / "skills" / "custom" / "SKILL.md").write_text(
                "keep", encoding="utf-8"
            )

            bin_dir.mkdir()
            fake_bun = bin_dir / "bun"
            fake_bun.write_text(
                f"#!{sys.executable}\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                f"Path({str(bun_log)!r}).write_text(json.dumps(sys.argv[1:]))\n"
                "home = Path(os.environ['HOME'])\n"
                "skill = os.environ['TEST_SKILL_NAME']\n"
                "(home / '.codex' / 'skills' / skill).mkdir(parents=True, exist_ok=True)\n"
                "(home / '.codex' / 'skills' / skill / 'SKILL.md').write_text(skill)\n"
                "(home / '.codex' / 'ai-skills').mkdir(parents=True, exist_ok=True)\n"
                "(home / '.codex' / 'ai-skills' / 'manifest.json').write_text("
                "json.dumps({'skills': [skill]}))\n",
                encoding="utf-8",
            )
            fake_bun.chmod(0o755)

            old_path = os.environ.get("PATH", "")
            os.environ["PATH"] = f"{bin_dir}:{old_path}"
            os.environ["TEST_SKILL_NAME"] = "demo"
            try:
                sync.sync_local(
                    cache,
                    str(origin),
                    home=home,
                    mirror_claude=True,
                    lock_file=lock_file,
                )
                self.assertEqual(
                    json.loads(bun_log.read_text(encoding="utf-8")),
                    ["src/cli.ts", "sync", "local", "--source", "origin/main"],
                )
                self.assertTrue((cache / "CACHEDIR.TAG").is_file())
                self.assertEqual(
                    (home / ".claude" / "skills" / "demo" / "SKILL.md").read_text(
                        encoding="utf-8"
                    ),
                    "demo",
                )
                self.assertTrue(
                    (home / ".claude" / "skills" / "custom" / "SKILL.md").is_file()
                )

                (work / "src" / "harnesses").mkdir(parents=True)
                (work / "src" / "harnesses" / "claude.ts").write_text(
                    "export {};\n", encoding="utf-8"
                )
                git(work, "add", ".")
                git(work, "commit", "-q", "--no-gpg-sign", "-m", "add native claude")
                git(work, "push", "-q", "origin", "main")

                os.environ["TEST_SKILL_NAME"] = "demo2"
                sync.sync_local(
                    cache,
                    str(origin),
                    home=home,
                    mirror_claude=True,
                    lock_file=lock_file,
                )
                self.assertFalse((home / ".claude" / "skills" / "demo2").exists())
            finally:
                os.environ["PATH"] = old_path
                os.environ.pop("TEST_SKILL_NAME", None)


if __name__ == "__main__":
    unittest.main()
