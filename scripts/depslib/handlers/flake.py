from ..core import Result, lock_pins

NAME = "flake"
SHOWN = 3


def changed_inputs(before, after):
    return [
        f"{name} {before.get(name, 'new')} → {pin}"
        for name, pin in after.items()
        if before.get(name) != pin
    ]


def check(context):
    lock_pins(context.root / "flake.lock")


def update(context):
    lock = context.root / "flake.lock"
    before = lock_pins(lock)
    context.run("nix", "flake", "update")
    changes = changed_inputs(before, lock_pins(lock))
    if not changes:
        return Result("up to date", changed=False)
    names = [change.split()[0] for change in changes]
    summary = f"{len(names)} inputs: " + ", ".join(names[:SHOWN])
    if len(names) > SHOWN:
        summary += f" +{len(names) - SHOWN}"
    return Result(summary, details=changes)
