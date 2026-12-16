import itertools
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


def launcher_script(runner, command):
    launcher = Path(__file__).with_name("amp-launch.py").resolve()
    prefix = shlex.join([os.sys.executable, str(launcher), str(command), runner])
    return f'exec {prefix} "$PWD" "$@"\n'


def account_script(account, amp):
    return (
        Path(__file__)
        .with_name("amp-account.sh")
        .read_text()
        .replace("@account@", shlex.quote(account))
        .replace("@amp@", shlex.quote(str(amp)))
        .replace("@python@", shlex.quote(os.sys.executable))
        .replace(
            "@bwrap-helper@",
            shlex.quote(str(Path(__file__).with_name("amp-bwrap.py").resolve())),
        )
    )


class AccountsTest(unittest.TestCase):
    def test_runner_arguments(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            home = base / "home with spaces"
            home.mkdir()
            env = {**os.environ, "HOME": str(home)}
            probe = base / "probe.py"
            probe.write_text(
                f"#!{os.sys.executable}\n"
                "import json, sys\nprint(json.dumps(sys.argv[1:]))\n"
            )
            probe.chmod(0o700)
            launcher = base / "launcher.sh"
            executor = ["--executor", "runner:test-host"]
            default_flags = executor + ["--runner-dir", str(home)]
            cases = [
                ("test-host", ["l"], []),
                ("test-host", [], default_flags),
                ("test-host", ["--mode", "high"], default_flags),
                ("test-host", ["--future-option", "two words", ""], default_flags),
                ("test-host", ["--runner-dir", "/other checkout"], executor),
                ("test-host", ["--runner-dir=/other checkout"], executor),
                (
                    "test-host",
                    ["--runner-dir", "/first", "--runner-dir=/second"],
                    executor,
                ),
                ("test-host", ["--executor", "local"], []),
                ("test-host", ["--future-option", "--executor=orb"], []),
                (
                    "test-host",
                    ["--executor=runner:another-host", "--runner-dir=/other"],
                    [],
                ),
                (
                    "test-host",
                    ["--executor-extra", "local", "--runner-directory=/other"],
                    default_flags,
                ),
                ("test-host", ["last", "--mode", "high"], []),
                ("test-host", ["threads", "continue", "T-test"], []),
                ("test-host", ["future-command", "two words", ""], []),
                ("test-host", ["threads", "new", "--executor=orb"], []),
                ("test-host", ["--title", "last"], default_flags),
                ("test-host", ["--title", "--executor"], []),
                ("test-host", ["--title=--executor"], default_flags),
                ("test-host", ["--title", "--runner-dir"], executor),
                (
                    "test-host",
                    ["--", "--executor=local", "--runner-dir=/other"],
                    default_flags,
                ),
                (
                    "test-host",
                    ["--runner-dir", "/other", "--", "--executor=local"],
                    executor,
                ),
                (
                    "test-host",
                    ["--executor=local", "--", "--runner-dir=/other"],
                    [],
                ),
                ("", [], []),
                ("", ["--runner-dir", "/other"], []),
            ]
            for runner, arguments, defaults in cases:
                with self.subTest(runner=runner, arguments=arguments):
                    launcher.write_text(launcher_script(runner, probe))
                    result = subprocess.run(
                        ["sh", str(launcher), *arguments],
                        input="",
                        text=True,
                        capture_output=True,
                        env=env,
                        cwd=home,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(result.stdout), defaults + arguments)

    def test_system_ssh_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            env = {**os.environ, "HOME": tmp}
            for kind in ("CONFIG", "DATA", "CACHE", "STATE"):
                env[f"XDG_{kind}_HOME"] = str(base / kind.lower())
            launcher = base / "launcher.sh"
            launcher.write_text(account_script("personal", "ssh"))
            launcher.chmod(0o700)
            # NOTE: git credential helpers start one account inside another.
            nested = base / "nested.sh"
            nested.write_text(account_script("work", launcher))
            for script, (host, proxy) in itertools.product(
                (launcher, nested),
                (
                    ("github.com", None),
                    ("qemu:system/test", "libvirt-ssh-proxy"),
                    ("vsock/3", "systemd-ssh-proxy"),
                ),
            ):
                with self.subTest(script=script.name, host=host):
                    result = subprocess.run(
                        ["sh", str(script), "-G", host],
                        text=True,
                        capture_output=True,
                        env=env,
                        cwd=base,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    settings = dict(
                        line.split(" ", 1) for line in result.stdout.splitlines()
                    )
                    self.assertEqual(
                        settings["globalknownhostsfile"], "/etc/ssh/ssh_known_hosts"
                    )
                    if proxy:
                        self.assertIn(proxy, settings["proxycommand"])
                        self.assertEqual(settings["proxyusefdpass"], "yes")

    def test_account_mounts(self):
        for symlinks in (False, True):
            with self.subTest(symlinks=symlinks), tempfile.TemporaryDirectory() as tmp:
                base = Path(tmp)
                home = base / "home with spaces"
                home.mkdir()
                env = {
                    **os.environ,
                    "HOME": str(home),
                    "AMP_API_KEY": "test-only",
                    "AMP_SETTINGS_FILE": "/wrong/settings.json",
                    "AMP_LOG_FILE": "/wrong/log",
                }
                paths = {"home": home / ".amp"}
                for kind in ("CONFIG", "DATA", "CACHE", "STATE"):
                    parent = home / kind.lower()
                    env[f"XDG_{kind}_HOME"] = str(parent)
                    paths[kind.lower()] = parent / "amp"
                for kind, path in paths.items():
                    path.parent.mkdir(parents=True, exist_ok=True)
                    if symlinks:
                        target = base / f"persist-{kind}"
                        target.mkdir()
                        path.symlink_to(target)
                    else:
                        path.mkdir()
                    (path / "marker").write_text("host")

                probe = base / "probe.py"
                probe.write_text(
                    f"#!{os.sys.executable}\n"
                    "import json, os, pathlib, sys\n"
                    "with open('/dev/null', 'w') as device: device.write('test')\n"
                    f"paths = {list(map(str, paths.values()))!r}\n"
                    f"agents = pathlib.Path({str(paths['config'] / 'AGENTS.md')!r})\n"
                    "before = []\n"
                    "for path in paths:\n"
                    "    marker = pathlib.Path(path) / 'marker'\n"
                    "    before.append(marker.read_text() if marker.exists() else None)\n"
                    "    temp = marker.with_suffix('.tmp')\n"
                    "    temp.write_text(sys.argv[1])\n"
                    "    temp.replace(marker)\n"
                    "print(json.dumps([before, "
                    "agents.read_text() if agents.exists() else None, "
                    "sys.argv[1:], sys.stdin.read(), "
                    "os.getcwd(), [os.getenv(k) for k in "
                    "['AMP_API_KEY', 'AMP_SETTINGS_FILE', 'AMP_LOG_FILE']], "
                    "os.stat('/tmp/.X11-unix').st_uid == os.getuid()]))\n"
                    "sys.exit(int(sys.argv[2]))\n"
                )
                probe.chmod(0o700)
                launcher = base / "launcher.sh"
                for account, expected, agents in (
                    ("work", None, None),
                    ("personal", None, "shared"),
                    ("work", "work", "shared"),
                ):
                    if agents:
                        agents_file = paths["config"] / "AGENTS.md"
                        if symlinks:
                            # NOTE: home-manager links AGENTS.md into /nix/store.
                            source = base / "store-AGENTS.md"
                            source.write_text(agents)
                            agents_file.unlink(missing_ok=True)
                            agents_file.symlink_to(source)
                        else:
                            agents_file.write_text(agents)
                    launcher.write_text(account_script(account, probe))
                    result = subprocess.run(
                        ["sh", str(launcher), account, "17", "two words", ""],
                        input="piped input",
                        text=True,
                        capture_output=True,
                        env=env,
                        cwd=home,
                    )
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertEqual(
                        json.loads(result.stdout),
                        [
                            [expected] * 5,
                            agents,
                            [account, "17", "two words", ""],
                            "piped input",
                            str(home),
                            [None] * 3,
                            True,
                        ],
                    )
                for path in paths.values():
                    self.assertEqual((path / "marker").read_text(), "host")
                for account in ("work", "personal"):
                    root = home / "data/amp-accounts" / account
                    self.assertEqual(root.stat().st_mode & 0o777, 0o700)
                    for kind in paths:
                        self.assertEqual((root / kind / "marker").read_text(), account)


if __name__ == "__main__":
    unittest.main()
