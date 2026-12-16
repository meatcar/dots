import base64
import json
import re

from ..core import DependencyError, Result, bumped, match_one, replace_exact

NAME = "parakeet-models"
REPO = "mudler/parakeet-cpp-gguf"
ATTRIBUTE = ".#legacyPackages.x86_64-linux.parakeet-transcribe"


def path(context):
    return context.root / "pkgs/parakeet-transcribe/default.nix"


def pins(source):
    revision = match_one(source, rf"huggingface\.co/{REPO}/resolve/([0-9a-f]{{40}})/")
    models = dict(
        re.findall(r'\(model "([^"]+)" "(sha256-[^"]+)"\)', source.read_text())
    )
    if not models:
        raise DependencyError(f"{source}: no pinned models found")
    return revision, models


def check(context):
    pins(path(context))


def update(context):
    source = path(context)
    old_revision, models = pins(source)
    api = f"https://huggingface.co/api/models/{REPO}"
    revision = json.loads(context.fetch_text(f"{api}/revision/main"))["sha"]
    if revision == old_revision:
        return Result("up to date", changed=False)

    # LFS object ids are the files' sha256, so no download is needed
    files = {
        entry["path"]: entry.get("lfs", {}).get("oid")
        for entry in json.loads(context.fetch_text(f"{api}/tree/{revision}"))
    }
    hashes = {}
    for name in models:
        if not files.get(name):
            raise DependencyError(f"{REPO}@{revision[:7]} has no LFS file {name}")
        hashes[name] = "sha256-" + base64.b64encode(bytes.fromhex(files[name])).decode()

    replace_exact(source, f"/resolve/{old_revision}/", f"/resolve/{revision}/")
    for name, old_hash in models.items():
        replace_exact(
            source,
            f'(model "{name}" "{old_hash}")',
            f'(model "{name}" "{hashes[name]}")',
        )
    context.run("nix", "build", ATTRIBUTE, "--no-link", "--no-eval-cache")
    check(context)
    return bumped(old_revision[:7], revision[:7])
