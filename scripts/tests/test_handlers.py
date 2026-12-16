import base64
import json
import pathlib
import subprocess
import sys
import tempfile
import types
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))

from depslib import cli
from depslib.handlers import (
    amp_completions,
    flake,
    flatpak,
    opensessions,
    swaync_theme,
)
from depslib.core import DependencyError


class HandlerCheckTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def write(self, relative, content):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        return path

    def test_amp_completions_requires_a_non_flake_pin(self):
        lock = self.write(
            "flake.lock",
            json.dumps({"nodes": {"amp-completions": {"flake": False}}}),
        )
        amp_completions.check(types.SimpleNamespace(root=self.root))

        lock.write_text(json.dumps({"nodes": {"amp-completions": {"flake": True}}}))
        with self.assertRaisesRegex(DependencyError, "non-flake input"):
            amp_completions.check(types.SimpleNamespace(root=self.root))

    def lock(self, revision):
        return json.dumps(
            {
                "nodes": {
                    "root": {"inputs": {"amp-completions": "amp-completions"}},
                    "amp-completions": {"flake": False, "locked": {"rev": revision}},
                }
            }
        )

    def test_amp_completions_updates_only_its_pin(self):
        lock = self.write("flake.lock", self.lock("1111111aaa"))
        calls = []

        def run(*args):
            calls.append(args)
            lock.write_text(self.lock("2222222bbb"))

        result = amp_completions.update(types.SimpleNamespace(root=self.root, run=run))

        self.assertEqual(calls, [("nix", "flake", "update", "amp-completions")])
        self.assertEqual(result.summary, "1111111 → 2222222")

    def flatpak_context(self, accept_rollbacks):
        def info(commit, version, date):
            return (
                "            ID: com.nvidia.geforcenow\n"
                "    Collection: \n"
                f"        Commit: {commit}\n"
                f"       Subject: Version:{version} Severity:recommended\n"
                f"          Date: {date}\n"
            )

        outputs = {
            "--app": "com.nvidia.geforcenow\tGeForceNOW\nit.mijorus.gearlever\tflathub\n",
            "--columns=ref": "com.nvidia.geforcenow/x86_64/master\n"
            "it.mijorus.gearlever/x86_64/stable\n"
            "org.freedesktop.Platform/x86_64/24.08\n",
            ("info", "com.nvidia.geforcenow"): info(
                "newer", "2.0.91.121", "2026-12-02 01:00:13 +0000"
            ),
            ("remote-info", "com.nvidia.geforcenow"): info(
                "older", "2.0.90.126", "2026-11-02 12:25:51 +0000"
            ),
            ("info", "it.mijorus.gearlever"): info(
                "same", "1", "2026-11-01 00:00:00 +0000"
            ),
            ("remote-info", "it.mijorus.gearlever"): info(
                "same", "1", "2026-11-01 00:00:00 +0000"
            ),
        }

        def output(*command):
            if command[1] == "list":
                return outputs[command[3]]
            return outputs[(command[1], command[-1])]

        calls = []
        context = types.SimpleNamespace(
            output=output,
            run=lambda *command: calls.append(command),
            accept_rollbacks=accept_rollbacks,
        )
        return context, calls

    def test_flatpak_holds_back_rolled_back_apps_and_warns(self):
        context, calls = self.flatpak_context(accept_rollbacks=False)
        result = flatpak.update(context)
        self.assertEqual(
            calls,
            [
                (
                    "flatpak",
                    "update",
                    "--user",
                    "--assumeyes",
                    "--noninteractive",
                    "it.mijorus.gearlever/x86_64/stable",
                    "org.freedesktop.Platform/x86_64/24.08",
                )
            ],
        )
        self.assertTrue(result.warning)
        self.assertIn("geforcenow 2.0.91.121 → 2.0.90.126", result.summary)
        self.assertIn("--accept-rollbacks", result.notes[0])

    def test_flatpak_accepts_rollbacks_on_request(self):
        context, calls = self.flatpak_context(accept_rollbacks=True)
        result = flatpak.update(context)
        self.assertEqual(
            calls[-1],
            (
                "flatpak",
                "update",
                "--user",
                "--assumeyes",
                "--noninteractive",
                "--commit=older",
                "com.nvidia.geforcenow",
            ),
        )
        self.assertFalse(result.warning)

    def test_flake_reports_changed_inputs_only(self):
        self.assertEqual(
            flake.changed_inputs(
                {"nixpkgs": "aaaaaaa", "zen": "bbbbbbb"},
                {"nixpkgs": "aaaaaaa", "zen": "ccccccc", "new": "ddddddd"},
            ),
            ["zen bbbbbbb → ccccccc", "new new → ddddddd"],
        )

    def test_forgemap_stops_when_already_current(self):
        source = self.write(
            "pkgs/forgemap/default.nix",
            '  version = "1.2.3";\n'
            "  src = fetchFromGitHub {\n"
            '    hash = "sha256-source";\n'
            "  };\n"
            '  cargoHash = "sha256-dependencies";\n',
        )
        before = source.read_text()
        context = types.SimpleNamespace(
            root=self.root,
            latest_release=lambda repo: {"tag_name": "v1.2.3"},
            run=lambda *args, **kwargs: self.fail("no build when current"),
        )
        result = cli.discover_handlers()["forgemap"].update(context)
        self.assertFalse(result.changed)
        self.assertEqual(source.read_text(), before)

    def test_opensessions_requires_two_hashes_and_versioned_binary(self):
        self.write(
            "pkgs/opensessions/default.nix",
            '  version = "1.0.0";\n'
            '    hash = "sha256-source";\n'
            '      url = "releases/download/v${version}/opensessions-sidebar";\n'
            '      hash = "sha256-binary";\n',
        )
        opensessions.check(types.SimpleNamespace(root=self.root))

    def assert_package_update(self, name, repository, dependency_attribute, dependency):
        source = self.write(
            f"pkgs/{name}/default.nix",
            '  version = "1.2.3";\n' + dependency + "  src = fetchFromGitHub {\n"
            '    tag = "v${finalAttrs.version}";\n'
            '    hash = "sha256-old-source";\n'
            "  };\n",
        )
        calls = []
        attribute = f".#legacyPackages.x86_64-linux.{name}"

        def latest_release(repo):
            self.assertEqual(repo, repository)
            return {"tag_name": "v9.8.7"}

        def run(*command, **kwargs):
            calls.append(command[2])
            self.assertIn('version = "9.8.7";', source.read_text())
            if command[2] == f"{attribute}.src":
                self.assertIn('"sha256-old-dependencies"', source.read_text())
                hash_value = "sha256-new-source"
            else:
                self.assertEqual(command[2], f"{attribute}.{dependency_attribute}")
                self.assertIn('hash = "sha256-new-source";', source.read_text())
                hash_value = "sha256-new-dependencies"
            if kwargs.get("check") is False:
                return subprocess.CompletedProcess(
                    command, 1, "", f"got: {hash_value}\n"
                )
            self.assertIn(f'"{hash_value}"', source.read_text())
            return subprocess.CompletedProcess(command, 0, "", "")

        context = types.SimpleNamespace(
            root=self.root,
            latest_release=latest_release,
            run=run,
            verify=lambda: calls.append("verify"),
        )
        cli.main(["update", name], context)
        self.assertEqual(
            calls,
            [f"{attribute}.src"] * 2
            + [f"{attribute}.{dependency_attribute}"] * 2
            + ["verify"],
        )

    def test_hrd_tracks_fork_branch_and_updates_source_before_go_dependencies(self):
        source = self.write(
            "pkgs/hrd/default.nix",
            '  version = "unstable-2026-09-30";\n'
            '    rev = "1111111111111111111111111111111111111111";\n'
            '    hash = "sha256-old-source";\n'
            '  vendorHash = "sha256-old-dependencies";\n',
        )
        calls = []
        attribute = ".#legacyPackages.x86_64-linux.hrd"

        def github(path):
            self.assertEqual(path, "/repos/meatcar/hrd/commits/fix/tui-root-groups")
            return {
                "sha": "2222222222222222222222222222222222222222",
                "commit": {"committer": {"date": "2026-10-04T21:10:32Z"}},
            }

        def run(*command, **kwargs):
            calls.append(command[2])
            text = source.read_text()
            self.assertIn('version = "unstable-2026-10-04";', text)
            self.assertIn('rev = "2222222222222222222222222222222222222222";', text)
            if command[2] == f"{attribute}.src":
                self.assertIn('vendorHash = "sha256-old-dependencies";', text)
                hash_value = "sha256-new-source"
            else:
                self.assertEqual(command[2], f"{attribute}.goModules")
                self.assertIn('hash = "sha256-new-source";', text)
                hash_value = "sha256-new-dependencies"
            if kwargs.get("check") is False:
                return subprocess.CompletedProcess(
                    command, 1, "", f"got: {hash_value}\n"
                )
            self.assertIn(f'"{hash_value}"', text)
            return subprocess.CompletedProcess(command, 0, "", "")

        context = types.SimpleNamespace(
            root=self.root,
            github=github,
            run=run,
            verify=lambda: calls.append("verify"),
        )
        cli.main(["update", "hrd"], context)
        self.assertEqual(
            calls,
            [f"{attribute}.src"] * 2 + [f"{attribute}.goModules"] * 2 + ["verify"],
        )

    def test_amp_acp_tracks_main_and_updates_source_before_npm_dependencies(self):
        source = self.write(
            "pkgs/amp-acp/default.nix",
            '  version = "0.13.0-unstable-2026-12-01";\n'
            '    rev = "1111111111111111111111111111111111111111";\n'
            '    hash = "sha256-old-source";\n'
            '  npmDepsHash = "sha256-old-dependencies";\n',
        )
        calls = []
        attribute = ".#legacyPackages.x86_64-linux.amp-acp"

        def github(path):
            self.assertEqual(path, "/repos/tao12345666333/amp-acp/commits/main")
            return {
                "sha": "2222222222222222222222222222222222222222",
                "commit": {"committer": {"date": "2026-12-02T12:24:45Z"}},
            }

        def run(*command, **kwargs):
            calls.append(command[2])
            text = source.read_text()
            self.assertIn('version = "0.13.0-unstable-2026-12-02";', text)
            self.assertIn('rev = "2222222222222222222222222222222222222222";', text)
            if command[2] == f"{attribute}.src":
                self.assertIn('npmDepsHash = "sha256-old-dependencies";', text)
                hash_value = "sha256-new-source"
            else:
                self.assertEqual(command[2], f"{attribute}.npmDeps")
                self.assertIn('hash = "sha256-new-source";', text)
                hash_value = "sha256-new-dependencies"
            if kwargs.get("check") is False:
                return subprocess.CompletedProcess(
                    command, 1, "", f"got: {hash_value}\n"
                )
            self.assertIn(f'"{hash_value}"', text)
            return subprocess.CompletedProcess(command, 0, "", "")

        context = types.SimpleNamespace(
            root=self.root,
            github=github,
            run=run,
            verify=lambda: calls.append("verify"),
        )
        cli.main(["update", "amp-acp"], context)
        self.assertEqual(
            calls,
            [f"{attribute}.src"] * 2 + [f"{attribute}.npmDeps"] * 2 + ["verify"],
        )

    def test_insta360_linux_tracks_main_with_package_json_version(self):
        source = self.write(
            "pkgs/insta360-linux/default.nix",
            '  version = "0.1.0-unstable-2026-03-03";\n'
            "  src = fetchFromGitHub {\n"
            '    rev = "1111111111111111111111111111111111111111";\n'
            '    hash = "sha256-old-source";\n'
            "  };\n"
            "  pnpmDeps = fetchPnpmDeps {\n"
            '    hash = "sha256-old-dependencies";\n'
            "  };\n",
        )
        revision = "2222222222222222222222222222222222222222"
        attribute = ".#legacyPackages.x86_64-linux.insta360-linux"
        responses = {
            "/repos/EdenCoder/insta360-linux/commits/main": {
                "sha": revision,
                "commit": {"committer": {"date": "2026-10-04T21:10:32Z"}},
            },
            f"/repos/EdenCoder/insta360-linux/contents/package.json?ref={revision}": {
                "encoding": "base64",
                "content": base64.b64encode(b'{"version": "0.2.0"}').decode(),
            },
        }

        def run(*command, **kwargs):
            if kwargs.get("check") is False:
                hash_value = {
                    f"{attribute}.src": "sha256-new-source",
                    f"{attribute}.pnpmDeps": "sha256-new-dependencies",
                }[command[2]]
                return subprocess.CompletedProcess(
                    command, 1, "", f"got: {hash_value}\n"
                )
            return subprocess.CompletedProcess(command, 0, "", "")

        context = types.SimpleNamespace(
            root=self.root, github=responses.__getitem__, run=run, verify=lambda: None
        )
        cli.main(["update", "insta360-linux"], context)
        self.assertEqual(
            source.read_text(),
            '  version = "0.2.0-unstable-2026-10-04";\n'
            "  src = fetchFromGitHub {\n"
            f'    rev = "{revision}";\n'
            '    hash = "sha256-new-source";\n'
            "  };\n"
            "  pnpmDeps = fetchPnpmDeps {\n"
            '    hash = "sha256-new-dependencies";\n'
            "  };\n",
        )

    def test_forgemap_distinguishes_cargo_hash_from_source_hash(self):
        self.assert_package_update(
            "forgemap",
            "TitusKirch/forgemap",
            "cargoDeps",
            '  cargoHash = "sha256-old-dependencies";\n',
        )

    def test_pipewire_control_center_updates_release_and_source_hash(self):
        source = self.write(
            "pkgs/pipewire-control-center/default.nix",
            '  version = "1.2.3";\n'
            "  src = fetchFromGitHub {\n"
            '    tag = "v${finalAttrs.version}";\n'
            '    hash = "sha256-old-source";\n'
            "  };\n",
        )
        attribute = ".#legacyPackages.x86_64-linux.pipewire-control-center"

        def latest_release(repo):
            self.assertEqual(repo, "knightinfected/PipeWireController")
            return {"tag_name": "v9.8.7"}

        def run(*command, **kwargs):
            self.assertEqual(command[2], f"{attribute}.src")
            if kwargs.get("check") is False:
                return subprocess.CompletedProcess(
                    command, 1, "", "got: sha256-new-source\n"
                )
            return subprocess.CompletedProcess(command, 0, "", "")

        context = types.SimpleNamespace(
            root=self.root, latest_release=latest_release, run=run, verify=lambda: None
        )
        cli.main(["update", "pipewire-control-center"], context)
        self.assertEqual(
            source.read_text(),
            '  version = "9.8.7";\n'
            "  src = fetchFromGitHub {\n"
            '    tag = "v${finalAttrs.version}";\n'
            '    hash = "sha256-new-source";\n'
            "  };\n",
        )

    def test_amp_desktop_takes_its_version_from_the_apt_index(self):
        source = self.write(
            "pkgs/amp-desktop/default.nix",
            '  version = "0.1.1";\n'
            "  src = fetchurl {\n"
            '    url = "https://static.ampcode.com/linux/${finalAttrs.version}/x.deb";\n'
            '    hash = "sha256-old-source";\n'
            "  };\n",
        )
        index = (
            "Package: amp-desktop-beta\n"
            "Version: 0.2.0\n"
            "\n"
            "Package: amp-desktop\n"
            "Architecture: amd64\n"
            "Version: 0.1.2\n"
            "SHA256: 00\n"
        )
        attribute = ".#legacyPackages.x86_64-linux.amp-desktop"

        def run(*command, **kwargs):
            self.assertEqual(command[2], f"{attribute}.src")
            if kwargs.get("check") is False:
                return subprocess.CompletedProcess(
                    command, 1, "", "got: sha256-new-source\n"
                )
            return subprocess.CompletedProcess(command, 0, "", "")

        context = types.SimpleNamespace(
            root=self.root,
            fetch_text=lambda url: index,
            run=run,
            verify=lambda: None,
        )
        cli.main(["update", "amp-desktop"], context)
        self.assertEqual(
            source.read_text(),
            '  version = "0.1.2";\n'
            "  src = fetchurl {\n"
            '    url = "https://static.ampcode.com/linux/${finalAttrs.version}/x.deb";\n'
            '    hash = "sha256-new-source";\n'
            "  };\n",
        )

    def test_forgemap_rejects_missing_source_hash(self):
        self.write(
            "pkgs/forgemap/default.nix",
            '  version = "1.2.3";\n'
            "  src = fetchFromGitHub {\n"
            "    hash = lib.fakeHash;\n"
            "  };\n"
            '  cargoHash = "sha256-dependencies";\n',
        )
        with self.assertRaisesRegex(DependencyError, "expected one match"):
            cli.discover_handlers()["forgemap"].check(
                types.SimpleNamespace(root=self.root)
            )

    def test_swaync_theme_requires_lock_url_to_match_flake(self):
        url = "https://github.com/catppuccin/swaync/releases/download/v1.0.1/catppuccin-mocha.css"
        self.write("flake.nix", f'url = "{url}";\n')
        self.write(
            "flake.lock",
            json.dumps({"nodes": {swaync_theme.INPUT: {"locked": {"url": url}}}}),
        )
        swaync_theme.check(types.SimpleNamespace(root=self.root))

    def test_parakeet_models_pins_revision_and_lfs_hashes(self):
        old = "0" * 40
        new = "1" * 40
        url = f"https://huggingface.co/mudler/parakeet-cpp-gguf/resolve/{old}/${{name}}"
        source = self.write(
            "pkgs/parakeet-transcribe/default.nix",
            f'      url = "{url}";\n'
            '    (model "asr.gguf" "sha256-old-asr")\n'
            '    (model "diar.gguf" "sha256-old-diar")\n',
        )
        api = "https://huggingface.co/api/models/mudler/parakeet-cpp-gguf"
        # real oids; the expected SRI hashes below are the ones nix computed
        # for these files in pkgs/parakeet-transcribe
        asr_oid = "c484f673e7873761a31c38c2629afe0975dfb2025292730febd93f635489ad70"
        diar_oid = "76c5bb1fb20d82706142ad32769b7ab496d2458489473a000fd7074c52ceec22"
        responses = {
            f"{api}/revision/main": {"sha": new},
            f"{api}/tree/{new}": [
                {"path": "README.md"},
                {"path": "asr.gguf", "lfs": {"oid": asr_oid}},
                {"path": "diar.gguf", "lfs": {"oid": diar_oid}},
            ],
        }
        builds = []
        context = types.SimpleNamespace(
            root=self.root,
            fetch_text=lambda url: json.dumps(responses[url]),
            run=lambda *command: builds.append(source.read_text()),
        )

        result = cli.discover_handlers()["parakeet-models"].update(context)

        self.assertEqual(result.summary, "0000000 → 1111111")
        self.assertEqual(
            source.read_text(),
            f'      url = "{url.replace(old, new)}";\n'
            '    (model "asr.gguf" "sha256-xIT2c+eHN2GjHDjCYpr+CXXfsgJSknMP69k/Y1SJrXA=")\n'
            '    (model "diar.gguf" "sha256-dsW7H7INgnBhQq0ydpt6tJbSRYSJRzoAD9cHTFLO7CI=")\n',
        )
        self.assertEqual(builds, [source.read_text()])


if __name__ == "__main__":
    unittest.main()
