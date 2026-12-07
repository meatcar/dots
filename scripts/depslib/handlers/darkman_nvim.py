import re

from ..core import Result, bumped, match_one, refresh_hash, replace_exact

NAME = "darkman-nvim"
REPO = "4e554c4c/darkman.nvim"
BRANCH = "main"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.darkman-nvim"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(source, r'^    rev = "([0-9a-f]{40})";$'),
        match_one(source, r'^    sha256 = "([^"]*)";$'),
        match_one(source, r'^    vendorHash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/darkman-nvim/default.nix")


def update(context):
    source = context.root / "pkgs/darkman-nvim/default.nix"
    old_version, old_revision, source_hash, vendor_hash = pins(source)
    commit = context.github(f"/repos/{REPO}/commits/{BRANCH}")
    if commit["sha"] == old_revision:
        return Result("up to date", changed=False)
    date = commit["commit"]["committer"]["date"][:10]
    version = re.sub(r"\d{4}-\d{2}-\d{2}$", date, old_version)
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    replace_exact(source, f'rev = "{old_revision}";', f'rev = "{commit["sha"]}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    # the Go module is internal to the plugin, so its vendor hash surfaces
    # from building the plugin itself
    refresh_hash(context, source, vendor_hash, ATTRIBUTE)
    check(context)
    return bumped(f"{old_version} {old_revision[:7]}", f"{version} {commit['sha'][:7]}")
