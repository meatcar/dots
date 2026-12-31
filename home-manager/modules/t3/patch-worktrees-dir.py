"""Atomically set T3 Code's worktreesDirectory in settings.json when present."""

import argparse
import json
import os
from pathlib import Path
import sys


def resolve_target_dir(value: str) -> str:
    trimmed = value.strip()
    if not trimmed or not os.path.isabs(trimmed):
        raise ValueError(f"worktreesDirectory must be an absolute path: {value!r}")
    normalized = os.path.normpath(trimmed)
    if os.path.dirname(normalized) == normalized:
        raise ValueError(f"worktreesDirectory must not be a filesystem root: {value!r}")
    return normalized


def write_json_atomic(path: Path, data: dict, mode: int) -> None:
    tmp_path = path.with_name(f"{path.name}.tmp.{os.getpid()}")
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    fd = os.open(tmp_path, flags, mode)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, indent=2)
            handle.write("\n")
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, path)
    except BaseException:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def patch_settings(settings_path: Path, target_dir: str) -> str:
    normalized = resolve_target_dir(target_dir)
    if not settings_path.exists():
        return f"skipped: {settings_path} does not exist"

    mode = settings_path.stat().st_mode & 0o777
    parsed = json.loads(settings_path.read_text(encoding="utf-8"))
    if not isinstance(parsed, dict):
        raise ValueError(f"{settings_path} must contain a JSON object")

    current = parsed.get("worktreesDirectory")
    if isinstance(current, str) and current.strip() == normalized:
        return (
            f"unchanged: {settings_path} already sets worktreesDirectory={normalized}"
        )

    previous_raw = parsed.get("previousWorktreesDirectories")
    if previous_raw is not None and not isinstance(previous_raw, list):
        raise ValueError(
            f"{settings_path}: previousWorktreesDirectories must be a JSON array"
        )
    previous = [
        entry
        for entry in (previous_raw or [])
        if isinstance(entry, str) and entry.strip() and entry.strip() != normalized
    ]
    if isinstance(current, str) and current.strip() and current.strip() not in previous:
        previous.append(current.strip())

    parsed["worktreesDirectory"] = normalized
    if previous or previous_raw is not None:
        parsed["previousWorktreesDirectories"] = previous

    write_json_atomic(settings_path, parsed, mode)
    return f"updated: {settings_path} -> worktreesDirectory={normalized}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Set worktreesDirectory in T3 Code settings.json when it exists."
    )
    parser.add_argument(
        "--dir",
        required=True,
        dest="target_dir",
        help="Absolute path for T3 Code worktreesDirectory.",
    )
    parser.add_argument(
        "--settings",
        default=None,
        help="Path to T3 settings.json (default: ~/.t3/userdata/settings.json).",
    )
    args = parser.parse_args(argv)
    settings_path = (
        Path(args.settings)
        if args.settings
        else Path.home() / ".t3" / "userdata" / "settings.json"
    )
    try:
        message = patch_settings(settings_path, args.target_dir)
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f"patch-worktrees-dir: {exc}", file=sys.stderr)
        return 1
    print(message)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
