import datetime
import re

from ..core import Result

NAME = "flatpak"
SYSTEM = True
NONINTERACTIVE = ("--assumeyes", "--noninteractive")


def fields(output):
    pairs = (line.partition(":") for line in output.splitlines() if ":" in line)
    return {key.strip(): value.strip() for key, _, value in pairs}


def describe(info):
    match = re.search(r"Version:(\S+)", info.get("Subject", ""))
    return match.group(1) if match else info["Commit"][:7]


def date(info):
    return datetime.datetime.strptime(info["Date"], "%Y-%m-%d %H:%M:%S %z")


def rollbacks(context):
    found = {}
    apps = context.output(
        "flatpak", "list", "--user", "--app", "--columns=application,origin"
    )
    for line in apps.splitlines():
        app, origin = line.split("\t")
        installed = fields(context.output("flatpak", "info", "--user", app))
        remote = fields(context.output("flatpak", "remote-info", "--user", origin, app))
        if installed["Commit"] != remote["Commit"] and date(remote) < date(installed):
            found[app] = (installed, remote)
    return found


def check(context):
    context.run("flatpak", "list", "--user", "--app")


def update(context):
    rolled = rollbacks(context)
    refs = context.output("flatpak", "list", "--user", "--columns=ref").splitlines()
    held = [ref for ref in refs if ref.split("/")[0] in rolled]
    if rest := [ref for ref in refs if ref not in held]:
        context.run("flatpak", "update", "--user", *NONINTERACTIVE, *rest)
    if not rolled:
        return Result("done", changed=False)

    changes = [
        f"{app.split('.')[-1]} {describe(installed)} → {describe(remote)}"
        for app, (installed, remote) in rolled.items()
    ]
    if context.accept_rollbacks:
        for app, (_, remote) in rolled.items():
            context.run(
                "flatpak",
                "update",
                "--user",
                *NONINTERACTIVE,
                f"--commit={remote['Commit']}",
                app,
            )
        return Result("rolled back " + ", ".join(changes), changed=False)
    return Result(
        "rolled back upstream: " + ", ".join(changes),
        changed=False,
        warning=True,
        notes=["accept with: scripts/deps update flatpak --accept-rollbacks"],
    )
