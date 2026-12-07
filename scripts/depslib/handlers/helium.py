from ..core import bumped, match_one, refresh_hash, release_asset, replace_exact

NAME = "helium"
REPO = "imputnet/helium-linux"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.helium"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(source, r'^    hash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/helium/default.nix")


def update(context):
    source = context.root / "pkgs/helium/default.nix"
    old_version, source_hash = pins(source)
    release = context.latest_release(REPO)
    version = release["tag_name"]
    if version == old_version:
        return bumped(old_version, version)
    release_asset(release, [f"helium-{version}-x86_64.AppImage"])
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    check(context)
    return bumped(old_version, version)
