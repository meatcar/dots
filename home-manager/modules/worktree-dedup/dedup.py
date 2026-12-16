"""Run one whole-file deduplication at a time on Watson's persistent Btrfs."""

import fcntl
import os
import shutil
import signal
import subprocess
import sys
import uuid
from pathlib import Path

GIB = 1024**3
AC = Path("/sys/class/power_supply/AC/online")
TARGETS = {
    "andmyaxe": Path.home() / ".t3/worktrees/andmyaxe",
    "git": Path("/git"),
}


def filesystem_id(path):
    # BTRFS_IOC_FS_INFO on x86_64, fsid follows two u64 fields.
    fd = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = fcntl.ioctl(fd, 0x8400941F, bytes(1024))
        return uuid.UUID(bytes=info[16:32])
    finally:
        os.close(fd)


def stop_reason(target, metadata):
    if AC.read_text().strip() != "1":
        return "AC power disconnected"
    if shutil.disk_usage(target).free < 20 * GIB:
        return "less than 20 GiB available on disk"
    available = int((metadata / "total_bytes").read_text()) - sum(
        int((metadata / key).read_text())
        for key in (
            "bytes_used",
            "bytes_reserved",
            "bytes_may_use",
            "bytes_pinned",
            "bytes_readonly",
        )
    )
    if available < 2 * GIB:
        return "less than 2 GiB available in allocated Btrfs metadata"
    return None


def dedup(binary, target, database, metadata):
    if reason := stop_reason(target, metadata):
        print(f"Skipping {target}: {reason}")
        return False

    print(f"Starting {target}")
    command = [
        binary,
        "-d",
        "-r",
        "-q",
        "--cpu-threads=1",
        "--io-threads=1",
        "--dedupe-options=only_whole_files",
        "--batchsize=32768",
        f"--hashfile={database}",
        str(target),
    ]
    with subprocess.Popen(command) as process:
        try:
            while True:
                try:
                    result = process.wait(timeout=5)
                    break
                except subprocess.TimeoutExpired:
                    if reason := stop_reason(target, metadata):
                        print(f"Stopping {target}: {reason}")
                        return False
        finally:
            # Also interrupt safely if a sensor disappears or its read fails.
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
                process.wait()
        if result:
            raise subprocess.CalledProcessError(result, command)
    print(f"Finished {target}")
    return True


def main(binary, cache):
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    fsid = filesystem_id(cache)
    metadata = Path("/sys/fs/btrfs") / str(fsid) / "allocation/metadata"
    with (cache / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Worktree deduplication already running")
            return
        (cache / "CACHEDIR.TAG").write_text(
            "Signature: 8a477f597d28d172789f06886806bc55\n"
        )
        for name, target in TARGETS.items():
            if not target.is_dir():
                print(f"Skipping missing {target}")
                continue
            if target.resolve() != target or filesystem_id(target) != fsid:
                raise RuntimeError(f"Unexpected filesystem or symlink at {target}")
            if not dedup(binary, target, cache / f"{name}.db", metadata):
                break


if __name__ == "__main__":
    os.umask(0o077)
    main(sys.argv[1], Path(sys.argv[2]))
