from ..core import Result

NAME = "flatpak"
SYSTEM = True


def check(context):
    context.run("flatpak", "list", "--user", "--app")


def update(context):
    context.run("flatpak", "update", "--user", "--assumeyes", "--noninteractive")
    return Result("done", changed=False)
