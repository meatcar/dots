from ..core import bumped, match_one, refresh_hash, release_asset, replace_exact

NAME = "ardia"
REPO = "ardia-browser/ardia"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.ardia"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(source, r'^    hash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/ardia/default.nix")


def update(context):
    source = context.root / "pkgs/ardia/default.nix"
    old_version, source_hash = pins(source)
    # Nightly engine builds can fill the entire first page of releases.
    release = context.github(f"/repos/{REPO}/releases/latest")
    version = release["tag_name"].removeprefix("v")
    if version == old_version:
        return bumped(old_version, version)
    release_asset(release, [f"Ardia-{version}-linux-x64.tar.xz"])
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    check(context)
    return bumped(old_version, version)
