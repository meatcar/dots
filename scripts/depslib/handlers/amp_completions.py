from ..core import DependencyError, bumped, lock_pins, read_json

NAME = "amp-completions"


def check(context):
    pinned = read_json(context.root / "flake.lock")["nodes"][NAME]
    if pinned.get("flake") is not False:
        raise DependencyError(f"{NAME} must be a non-flake input")


def update(context):
    before = lock_pins(context.root / "flake.lock")[NAME]
    context.run("nix", "flake", "update", NAME)
    check(context)
    return bumped(before, lock_pins(context.root / "flake.lock")[NAME])
