import re

from ..core import Result, bumped, match_one, refresh_hash, replace_exact

NAME = "amp-acp"
REPO = "tao12345666333/amp-acp"
BRANCH = "main"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.amp-acp"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(source, r'^    rev = "([0-9a-f]{40})";$'),
        match_one(source, r'^    hash = "([^"]*)";$'),
        match_one(source, r'^  npmDepsHash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/amp-acp/default.nix")


def update(context):
    source = context.root / "pkgs/amp-acp/default.nix"
    old_version, old_revision, source_hash, npm_deps_hash = pins(source)
    commit = context.github(f"/repos/{REPO}/commits/{BRANCH}")
    if commit["sha"] == old_revision:
        return Result("up to date", changed=False)
    date = commit["commit"]["committer"]["date"][:10]
    version = re.sub(r"\d{4}-\d{2}-\d{2}$", date, old_version)
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    replace_exact(source, f'rev = "{old_revision}";', f'rev = "{commit["sha"]}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    refresh_hash(context, source, npm_deps_hash, f"{ATTRIBUTE}.npmDeps")
    check(context)
    return bumped(f"{old_version} {old_revision[:7]}", f"{version} {commit['sha'][:7]}")
