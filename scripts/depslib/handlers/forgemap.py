from ..core import bumped, match_one, refresh_hash, replace_exact

NAME = "forgemap"
REPO = "TitusKirch/forgemap"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.forgemap"


def pins(source):
    return (
        match_one(source, r'^  version = "([^"]*)";$'),
        match_one(
            source,
            r'^  src = fetchFromGitHub \{\n(?:    .*\n)*?    hash = "([^"]*)";$',
        ),
        match_one(source, r'^  cargoHash = "([^"]*)";$'),
    )


def check(context):
    pins(context.root / "pkgs/forgemap/default.nix")


def update(context):
    source = context.root / "pkgs/forgemap/default.nix"
    old_version, source_hash, cargo_hash = pins(source)
    version = context.latest_release(REPO)["tag_name"].removeprefix("v")
    if version == old_version:
        return bumped(old_version, version)
    replace_exact(source, f'version = "{old_version}";', f'version = "{version}";')
    refresh_hash(context, source, source_hash, f"{ATTRIBUTE}.src")
    refresh_hash(context, source, cargo_hash, f"{ATTRIBUTE}.cargoDeps")
    check(context)
    return bumped(old_version, version)
