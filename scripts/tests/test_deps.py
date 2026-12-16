import contextlib
import io
import os
import pathlib
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))

from depslib import cli, core


class FakeContext:
    def __init__(self):
        self.calls = []

    def verify(self):
        self.calls.append("verify")


def handler(name):
    return types.SimpleNamespace(
        NAME=name,
        check=lambda context: context.calls.append(f"check {name}"),
        update=lambda context: context.calls.append(f"update {name}"),
    )


class CliTest(unittest.TestCase):
    def setUp(self):
        self.context = FakeContext()
        self.handlers = {name: handler(name) for name in ("alpha", "beta")}

    def test_check_defaults_to_all_handlers_then_verifies(self):
        self.assertEqual(cli.main(["check"], self.context, self.handlers), 0)
        self.assertEqual(
            self.context.calls,
            ["check alpha", "check beta", "verify"],
        )

    def test_update_runs_selected_handler_then_verifies(self):
        self.assertEqual(cli.main(["update", "beta"], self.context, self.handlers), 0)
        self.assertEqual(self.context.calls, ["update beta", "verify"])

    def test_failed_update_continues_then_fails_naming_it(self):
        def fail(context):
            raise core.DependencyError("remote is broken")

        handlers = {
            "alpha": types.SimpleNamespace(NAME="alpha", update=fail),
            "beta": handler("beta"),
        }

        with self.assertRaisesRegex(core.DependencyError, "^1 failed: alpha$"):
            cli.main(["update", "--all"], self.context, handlers)
        self.assertEqual(self.context.calls, ["update beta", "verify"])

        self.context.calls.clear()
        with self.assertRaisesRegex(core.DependencyError, "stopped after alpha"):
            cli.main(["update", "--fail-fast", "--all"], self.context, handlers)
        self.assertEqual(self.context.calls, [])

    def test_update_skips_verify_when_nothing_changed(self):
        handlers = {
            "alpha": types.SimpleNamespace(
                NAME="alpha",
                update=lambda context: core.Result("up to date", changed=False),
            )
        }
        self.assertEqual(cli.main(["update", "--all"], self.context, handlers), 0)
        self.assertEqual(self.context.calls, [])

    def test_repo_only_skips_system_dependencies(self):
        self.handlers["beta"].SYSTEM = True
        cli.main(["update", "--repo-only", "--all"], self.context, self.handlers)
        self.assertEqual(self.context.calls, ["update alpha", "verify"])

    def test_long_failures_show_the_tail_unless_verbose(self):
        def fail(context):
            raise core.DependencyError("\n".join(f"line {n}" for n in range(30)))

        handlers = {"alpha": types.SimpleNamespace(NAME="alpha", update=fail)}
        for flags, hidden in (([], True), (["-v"], False)):
            stderr = io.StringIO()
            with (
                contextlib.redirect_stderr(stderr),
                contextlib.redirect_stdout(io.StringIO()),
            ):
                with self.assertRaises(core.DependencyError):
                    cli.main(["update", *flags, "alpha"], self.context, handlers)
            self.assertIn("line 29", stderr.getvalue())
            self.assertEqual("line 5\n" not in stderr.getvalue(), hidden)

    def test_failure_leads_with_the_error_line(self):
        def fail(context):
            raise core.DependencyError(
                "Info: org.freedesktop.Platform is end-of-life\n"
                "Updating app/com.nvidia.geforcenow/x86_64/master\n"
                "Error: Failed to update com.nvidia.geforcenow: older than current\n"
                "error: Cannot build 'top.drv'.\n"
            )

        handlers = {"flatpak": types.SimpleNamespace(NAME="flatpak", update=fail)}
        for flags, shows_info in (([], False), (["-v"], True)):
            stderr = io.StringIO()
            with (
                contextlib.redirect_stderr(stderr),
                contextlib.redirect_stdout(io.StringIO()),
            ):
                with self.assertRaises(core.DependencyError):
                    cli.main(["update", *flags, "flatpak"], self.context, handlers)
            first = stderr.getvalue().splitlines()[0]
            self.assertIn("flatpak", first)
            self.assertIn("Failed to update com.nvidia.geforcenow", first)
            self.assertNotIn("Error:", first)
            self.assertEqual("end-of-life" in stderr.getvalue(), shows_info)

    def test_update_requires_a_target(self):
        with self.assertRaisesRegex(core.DependencyError, "requires a dependency"):
            cli.main(["update"], self.context, self.handlers)

    def test_unknown_dependency_fails(self):
        with self.assertRaisesRegex(
            core.DependencyError, "unknown dependency: missing"
        ):
            cli.main(["check", "missing"], self.context, self.handlers)

    def test_flatpak_updates_gearlever_before_gearlever_updates_appimages(self):
        names = list(cli.discover_handlers())
        self.assertLess(names.index("flatpak"), names.index("gearlever"))


class Stream(io.StringIO):
    def __init__(self, tty):
        super().__init__()
        self.tty = tty

    def isatty(self):
        return self.tty


class CoreTest(unittest.TestCase):
    def test_paint_colors_only_terminals_without_no_color(self):
        with mock.patch.dict(os.environ, {"TERM": "xterm"}, clear=True):
            self.assertEqual(
                core.paint("hi", core.RED, Stream(True)), "\033[31mhi\033[0m"
            )
            self.assertEqual(core.paint("hi", core.RED, Stream(False)), "hi")
        with mock.patch.dict(os.environ, {"TERM": "xterm", "NO_COLOR": "1"}):
            self.assertEqual(core.paint("hi", core.RED, Stream(True)), "hi")

    def test_verify_builds_linux_hosts_and_evaluates_the_rest(self):
        context = core.Context("/", verbosity=0)
        calls = []
        context.run = lambda *command, **kwargs: calls.append(command[:3])
        context.verify()
        self.assertEqual(
            calls,
            [
                ("nix", "build", core.BUILDS[0]),
                ("nix", "eval", "--raw"),
                ("nix", "eval", "--raw"),
            ],
        )
        self.assertIn("deck", core.BUILDS[1])

    def test_github_token_prefers_environment_then_gh(self):
        context = core.Context("/")
        context.run = mock.Mock(
            return_value=subprocess.CompletedProcess([], 0, "gh-token\n", "")
        )
        with mock.patch.dict(os.environ, {"GITHUB_TOKEN": "env-token"}):
            self.assertEqual(context.github_token(), "env-token")
        context.run.assert_not_called()

        context = core.Context("/")
        context.run = mock.Mock(
            return_value=subprocess.CompletedProcess([], 0, "gh-token\n", "")
        )
        with (
            mock.patch.dict(os.environ, {}, clear=True),
            mock.patch("shutil.which", return_value="/bin/gh"),
        ):
            self.assertEqual(context.github_token(), "gh-token")
            self.assertEqual(context.github_token(), "gh-token")
        context.run.assert_called_once()

    def test_replace_exact_is_atomic_and_requires_one_match(self):
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "source.nix"
            path.write_text('hash = "old";\n')

            core.replace_exact(path, '"old"', '"new"')
            self.assertEqual(path.read_text(), 'hash = "new";\n')

            with self.assertRaisesRegex(
                core.DependencyError, "expected one occurrence"
            ):
                core.replace_exact(path, '"missing"', '"other"')

    def test_refresh_hash_writes_reported_hash(self):
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "source.nix"
            path.write_text('hash = "sha256-old";\n')
            results = [
                subprocess.CompletedProcess([], 1, "", "got: sha256-new\n"),
                subprocess.CompletedProcess([], 0, "", ""),
            ]
            context = types.SimpleNamespace(run=lambda *args, **kwargs: results.pop(0))

            core.refresh_hash(context, path, "sha256-old", ".#package")

            self.assertEqual(path.read_text(), 'hash = "sha256-new";\n')
            self.assertEqual(results, [])

    def test_refresh_hash_restores_original_on_unrelated_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "source.nix"
            path.write_text('hash = "sha256-old";\n')
            result = subprocess.CompletedProcess([], 1, "", "compile failed\n")
            context = types.SimpleNamespace(run=lambda *args, **kwargs: result)

            with self.assertRaisesRegex(core.DependencyError, "compile failed"):
                core.refresh_hash(context, path, "sha256-old", ".#package")

            self.assertEqual(path.read_text(), 'hash = "sha256-old";\n')


if __name__ == "__main__":
    unittest.main()
