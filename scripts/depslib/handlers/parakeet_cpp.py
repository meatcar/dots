from ..core import Result, bumped, match_one, refresh_hash, replace_exact

NAME = "parakeet-cpp"
REPO = "mudler/parakeet.cpp"
# diarization (`scene --diar`) lands on master before it reaches a release
BRANCH = "master"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.parakeet-cpp"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(source, r'^    rev = "([0-9a-f]{40})";$'),
        match_one(source, r'^    hash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/parakeet-cpp/default.nix")


def update(context):
    source = context.root / "pkgs/parakeet-cpp/default.nix"
    old_version, old_revision, source_hash = pins(source)
    commit = context.github(f"/repos/{REPO}/commits/{BRANCH}")
    if commit["sha"] == old_revision:
        return Result("up to date", changed=False)
    release = context.latest_release(REPO)["tag_name"].removeprefix("v")
    date = commit["commit"]["committer"]["date"][:10]
    version = f"{release}-unstable-{date}"
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    replace_exact(source, f'rev = "{old_revision}";', f'rev = "{commit["sha"]}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    check(context)
    return bumped(f"{old_version} {old_revision[:7]}", f"{version} {commit['sha'][:7]}")
