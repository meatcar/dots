import importlib
import pkgutil
import sys

from . import handlers
from .core import BOLD_BLUE, GREEN, RED, DependencyError, paint


def heading(text):
    print(paint(text, BOLD_BLUE, sys.stdout), flush=True)


def discover_handlers():
    discovered = {}
    for module_info in pkgutil.iter_modules(handlers.__path__, f"{handlers.__name__}."):
        module = importlib.import_module(module_info.name)
        discovered[module.NAME] = module
    return dict(sorted(discovered.items()))


def main(arguments, context, available=None):
    if available is None:
        available = discover_handlers()
    if not arguments:
        raise DependencyError(
            "usage: scripts/deps list|check|update [--fail-fast] [--all|NAME...]"
        )

    command, *targets = arguments
    fail_fast = "--fail-fast" in targets
    targets = [target for target in targets if target != "--fail-fast"]
    if command == "list":
        if targets:
            raise DependencyError("list does not accept dependency names")
        print(*available, sep="\n")
        return 0
    if command not in {"check", "update"}:
        raise DependencyError(f"unknown command: {command}")
    if command == "update" and not targets:
        raise DependencyError("update requires a dependency name or --all")
    if targets == ["--all"] or (command == "check" and not targets):
        targets = list(available)
    elif "--all" in targets:
        raise DependencyError("--all cannot be combined with dependency names")

    for name in targets:
        if name not in available:
            raise DependencyError(f"unknown dependency: {name}")

    failures = []
    for name in targets:
        heading(f"==> {command} {name}")
        try:
            getattr(available[name], command)(context)
        except DependencyError as error:
            if fail_fast:
                raise
            print(
                paint(f"deps: {name}: {error}", RED, sys.stderr),
                file=sys.stderr,
                flush=True,
            )
            failures.append(f"{name}: {error}")

    heading("==> verify watson")
    context.verify()
    if failures:
        raise DependencyError("failed:\n" + "\n".join(failures))
    print(paint("==> ok", GREEN, sys.stdout), flush=True)
    return 0
