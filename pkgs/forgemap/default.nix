{
  lib,
  rustPlatform,
  fetchFromGitHub,
  makeWrapper,
  pkg-config,
  git,
  gh,
  glab,
  aws-lc,
  sqlite,
  versionCheckHook,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "forgemap";
  version = "0.23.2";

  src = fetchFromGitHub {
    owner = "TitusKirch";
    repo = "forgemap";
    tag = "v${finalAttrs.version}";
    hash = "sha256-UFnQpMqcoRuUtJ6IlrO6JLLP6tepJZl7gH+CpmUlpyA=";
  };

  cargoHash = "sha256-mTpPEfcP842CVEq/MPqwRgIckSIjUHtM7OHtgWiYab4=";

  nativeBuildInputs = [
    makeWrapper
    pkg-config
  ];
  buildInputs = [
    aws-lc
    sqlite
  ];
  nativeCheckInputs = [ git ];
  preCheck = ''
    export HOME=$(mktemp -d)
  '';
  checkFlags = [
    # NOTE: These tests reject the world-writable sandbox root.
    "--skip=self_update_tests"
    # NOTE: These Python harnesses expect git and bash in /usr/bin.
    "--skip=collection_workflows"
    "--skip=mcp_workflows"
  ];

  postInstall = ''
    wrapProgram $out/bin/forgemap \
      --prefix PATH : ${
        lib.makeBinPath [
          git
          gh
          glab
        ]
      }
  '';

  nativeInstallCheckInputs = [ versionCheckHook ];
  doInstallCheck = true;

  meta = {
    description = "Clone and organize repositories by forge and owner";
    homepage = "https://github.com/TitusKirch/forgemap";
    license = lib.licenses.mit;
    mainProgram = "forgemap";
    platforms = lib.platforms.unix;
  };
})
