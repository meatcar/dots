"""Oneshot ai-skills sync helper invoked by ai-skills-watch on remote pushes."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

SKILL_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
CACHEDIR_TAG_SIGNATURE = "Signature: 8a477f597d28d172789f06886806bc55\n"
DEFAULT_REPO_URL = "https://github.com/meatcar/ai-skills.git"


def validate_skill_name(name: str) -> str:
    if not isinstance(name, str) or not SKILL_NAME_RE.match(name):
        raise ValueError(f"invalid skill name: {name!r}")
    return name


def atomic_write_bytes(path: Path, data: bytes, mode: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, path)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise


def ensure_cachedir_tag(cache_dir: Path) -> None:
    tag = cache_dir / "CACHEDIR.TAG"
    if not tag.exists():
        tag.write_text(CACHEDIR_TAG_SIGNATURE, encoding="utf-8")


def ensure_cache_repo(cache_dir: Path, repo_url: str, branch: str = "main") -> None:
    if (cache_dir / ".git").exists():
        subprocess.run(
            ["git", "-C", str(cache_dir), "fetch", "--quiet", "origin", branch],
            check=True,
        )
        subprocess.run(
            [
                "git",
                "-C",
                str(cache_dir),
                "checkout",
                "--quiet",
                "--force",
                "-B",
                branch,
                f"origin/{branch}",
            ],
            check=True,
        )
    else:
        if cache_dir.exists():
            shutil.rmtree(cache_dir)
        cache_dir.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            [
                "git",
                "clone",
                "--quiet",
                "--branch",
                branch,
                repo_url,
                str(cache_dir),
            ],
            check=True,
        )
    ensure_cachedir_tag(cache_dir)


def read_codex_manifest(home: Path) -> list[str]:
    manifest_path = home / ".codex" / "ai-skills" / "manifest.json"
    if not manifest_path.is_file():
        return []
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    raw_skills = data.get("skills", [])
    if not isinstance(raw_skills, list):
        raise TypeError(f"invalid skills list in {manifest_path}")
    return sorted({validate_skill_name(item) for item in raw_skills})


def mirror_codex_to_claude(home: Path, skills: list[str]) -> None:
    claude_skills_dir = home / ".claude" / "skills"
    claude_managed_dir = home / ".claude" / "ai-skills"
    manifest_path = claude_managed_dir / "manifest.json"
    claude_skills_dir.mkdir(parents=True, exist_ok=True)
    claude_managed_dir.mkdir(parents=True, exist_ok=True)

    previous: list[str] = []
    if manifest_path.is_file():
        prev_data = json.loads(manifest_path.read_text(encoding="utf-8"))
        if isinstance(prev_data, dict) and isinstance(prev_data.get("skills"), list):
            previous = [validate_skill_name(s) for s in prev_data["skills"]]

    current_set = set(skills)
    for stale in sorted(set(previous) - current_set):
        target = claude_skills_dir / stale
        if target.is_symlink() or target.is_file():
            target.unlink(missing_ok=True)
        elif target.is_dir():
            shutil.rmtree(target)

    codex_skills_dir = home / ".codex" / "skills"
    for name in skills:
        src = codex_skills_dir / name
        if not src.is_dir():
            continue
        dst = claude_skills_dir / name
        tmp_dir = Path(tempfile.mkdtemp(prefix=f".{name}.", dir=claude_skills_dir))
        try:
            staged = tmp_dir / name
            shutil.copytree(src, staged, symlinks=False)
            if dst.is_symlink() or dst.is_file():
                dst.unlink()
            elif dst.is_dir():
                shutil.rmtree(dst)
            os.replace(staged, dst)
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)

    manifest_bytes = (json.dumps({"skills": skills}, indent=2) + "\n").encode("utf-8")
    atomic_write_bytes(manifest_path, manifest_bytes, 0o600)


def sync_local(
    cache_dir: Path,
    repo_url: str,
    *,
    branch: str = "main",
    home: Path | None = None,
    mirror_claude: bool = True,
    lock_file: Path | None = None,
) -> None:
    resolved_home = home or Path(os.environ.get("HOME", str(Path.home())))

    def _run() -> None:
        ensure_cache_repo(cache_dir, repo_url, branch)
        env = os.environ.copy()
        env["HOME"] = str(resolved_home)
        subprocess.run(
            ["bun", "src/cli.ts", "sync", "local", "--source", f"origin/{branch}"],
            cwd=str(cache_dir),
            env=env,
            check=True,
        )
        native_claude = (cache_dir / "src" / "harnesses" / "claude.ts").is_file()
        if mirror_claude and not native_claude and (resolved_home / ".claude").is_dir():
            skills = read_codex_manifest(resolved_home)
            mirror_codex_to_claude(resolved_home, skills)

    if lock_file is None:
        _run()
        return

    lock_file.parent.mkdir(parents=True, exist_ok=True)
    with lock_file.open("a", encoding="utf-8") as handle:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        _run()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Clone/fetch ai-skills cache and sync local harnesses."
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
        / "ai-skills",
        help="Dedicated cache clone used for syncing.",
    )
    parser.add_argument(
        "--repo-url",
        default=DEFAULT_REPO_URL,
        help="Git remote URL cloned into --cache-dir.",
    )
    parser.add_argument(
        "--branch",
        default="main",
        help="Git branch fetched and synced from --repo-url.",
    )
    parser.add_argument(
        "--lock-file",
        type=Path,
        default=Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
        / "ai-skills.lock",
        help="Lock file preventing concurrent sync runs.",
    )
    parser.add_argument(
        "--mirror-claude",
        action=argparse.BooleanOptionalAction,
        default=True,
        help=(
            "Mirror managed Codex skills into ~/.claude/skills when "
            "src/harnesses/claude.ts is absent."
        ),
    )
    args = parser.parse_args(argv)
    sync_local(
        args.cache_dir,
        args.repo_url,
        branch=args.branch,
        mirror_claude=args.mirror_claude,
        lock_file=args.lock_file,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
