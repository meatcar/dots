import re

from ..core import Result, bumped, match_one, refresh_hash, replace_exact

NAME = "aw-watcher-tmux"
REPO = "akohlbecker/aw-watcher-tmux"
BRANCH = "master"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.aw-watcher-tmux"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(source, r'^    rev = "([0-9a-f]{40})";$'),
        match_one(source, r'^    hash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/aw-watcher-tmux/default.nix")


def update(context):
    source = context.root / "pkgs/aw-watcher-tmux/default.nix"
    old_version, old_revision, source_hash = pins(source)
    commit = context.github(f"/repos/{REPO}/commits/{BRANCH}")
    if commit["sha"] == old_revision:
        return Result("up to date", changed=False)
    date = commit["commit"]["committer"]["date"][:10]
    version = re.sub(r"\d{4}-\d{2}-\d{2}$", date, old_version)
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    replace_exact(source, f'rev = "{old_revision}";', f'rev = "{commit["sha"]}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    check(context)
    return bumped(f"{old_version} {old_revision[:7]}", f"{version} {commit['sha'][:7]}")
