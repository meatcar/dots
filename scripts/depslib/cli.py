import argparse
import importlib
import pkgutil
import re
import sys

from . import handlers
from .core import DIM, GREEN, HOSTS, RED, YELLOW, DependencyError, Result, paint

ERROR_LINES = 8
ERROR = re.compile(r"^error:\s*", re.IGNORECASE)


def discover_handlers():
    discovered = {}
    for module_info in pkgutil.iter_modules(handlers.__path__, f"{handlers.__name__}."):
        module = importlib.import_module(module_info.name)
        discovered[module.NAME] = module
    return dict(sorted(discovered.items()))


def parser():
    options = argparse.ArgumentParser(add_help=False)
    options.add_argument(
        "-v",
        "--verbose",
        action="count",
        default=0,
        help="-v: show commands, details and full errors; -vv: also stream command output",
    )
    options.add_argument(
        "--fail-fast", action="store_true", help="stop at the first failure"
    )
    options.add_argument(
        "--accept-rollbacks",
        action="store_true",
        help="downgrade flatpak apps whose publisher rolled back a release",
    )
    options.add_argument(
        "--repo-only",
        action="store_true",
        help="skip dependencies installed outside the repo (flatpak, gearlever)",
    )
    root = argparse.ArgumentParser(prog="scripts/deps")
    commands = root.add_subparsers(dest="command", required=True)
    commands.add_parser("list", help="list dependencies")
    for name, help_text in (
        ("check", "check pins, then verify the hosts"),
        ("update", "update pins, then verify the hosts if anything changed"),
    ):
        command = commands.add_parser(name, parents=[options], help=help_text)
        command.add_argument("--all", action="store_true")
        command.add_argument("names", nargs="*", metavar="NAME")
    return root


class Report:
    def __init__(self, verbosity, width):
        self.verbosity = verbosity
        self.width = width
        self.live = verbosity == 0 and sys.stdout.isatty()

    def start(self, name):
        if self.live:
            print(
                paint(f"  {name:<{self.width}}  …", DIM, sys.stdout), end="", flush=True
            )

    def line(self, mark, color, name, text, stream=sys.stdout):
        if self.live:
            print("\r\033[K", end="")
        label = f"{paint(mark, color, stream)} {name:<{self.width}}  "
        print(label + text, file=stream, flush=True)

    def result(self, name, result):
        if result.warning:
            self.line("!", YELLOW, name, paint(result.summary, YELLOW, sys.stdout))
        elif result.changed:
            self.line("✓", GREEN, name, result.summary)
        else:
            self.line("·", DIM, name, paint(result.summary, DIM, sys.stdout))
        for note in result.notes + (result.details if self.verbosity else []):
            print(paint(f"    {note}", DIM, sys.stdout))

    def failure(self, name, error):
        lines = str(error).strip().splitlines() or ["failed"]
        index = next(
            (i for i, line in enumerate(lines) if ERROR.match(line)), len(lines) - 1
        )
        headline = ERROR.sub("", lines[index])
        self.line("✗", RED, name, paint(headline, RED, sys.stderr), sys.stderr)
        rest = lines[:index] + lines[index + 1 :]
        if not self.verbosity:
            shown = lines[index + 1 : index + 1 + ERROR_LINES]
            if hidden := len(rest) - len(shown):
                shown.append(f"(-v shows {hidden} more lines)")
            rest = shown
        for line in rest:
            print(paint(f"    {line}", DIM, sys.stderr), file=sys.stderr)


def main(arguments, context, available=None):
    if available is None:
        available = discover_handlers()
    args = parser().parse_args(arguments)
    if args.command == "list":
        print(*available, sep="\n")
        return 0

    if args.all and args.names:
        raise DependencyError("--all cannot be combined with dependency names")
    if args.command == "update" and not (args.all or args.names):
        raise DependencyError("update requires a dependency name or --all")
    for name in args.names:
        if name not in available:
            raise DependencyError(f"unknown dependency: {name}")
    targets = args.names or [
        name
        for name, handler in available.items()
        if not (args.repo_only and getattr(handler, "SYSTEM", False))
    ]

    context.verbosity = args.verbose
    context.accept_rollbacks = args.accept_rollbacks
    report = Report(args.verbose, max(len(name) for name in [*targets, "verify"]))
    failures = []
    changed = args.command == "check"
    for name in targets:
        report.start(name)
        try:
            result = getattr(available[name], args.command)(context)
        except DependencyError as error:
            report.failure(name, error)
            failures.append(name)
            if args.fail_fast:
                raise DependencyError(f"stopped after {name} failed") from error
            continue
        result = result or Result("ok" if args.command == "check" else "done")
        changed = changed or result.changed
        report.result(name, result)

    if changed:
        report.start("verify")
        try:
            context.verify()
        except DependencyError as error:
            report.failure("verify", error)
            failures.append("verify")
        else:
            report.result("verify", Result(HOSTS))
    else:
        report.result("verify", Result("skipped, nothing changed", changed=False))

    if failures:
        raise DependencyError(f"{len(failures)} failed: {', '.join(failures)}")
    return 0
