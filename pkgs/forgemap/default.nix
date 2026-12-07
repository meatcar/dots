{
  lib,
  rustPlatform,
  fetchFromGitHub,
  makeWrapper,
  git,
  gh,
  glab,
  sqlite,
  versionCheckHook,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "forgemap";
  version = "0.18.1";

  src = fetchFromGitHub {
    owner = "TitusKirch";
    repo = "forgemap";
    tag = "v${finalAttrs.version}";
    hash = "sha256-ZvxfYoEap+ehVSriqi76EWOStlItCACbrFyyaXT7R0M=";
  };

  cargoHash = "sha256-33svQXgOgInQK6YReeyY32Jhx2z41P842HAG6iKq52U=";

  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ sqlite ];
  nativeCheckInputs = [ git ];
  checkFlags = [
    # NOTE: These tests reject the world-writable sandbox root.
    "--skip=self_update_tests"
    # NOTE: This Python harness expects git and bash in /usr/bin.
    "--skip=collection_workflows"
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
