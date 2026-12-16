{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  bun,
  nodejs,
  makeWrapper,
}:
buildNpmPackage (_finalAttrs: {
  pname = "amp-acp";
  version = "0.13.0-unstable-2026-12-02";

  src = fetchFromGitHub {
    owner = "tao12345666333";
    repo = "amp-acp";
    rev = "060f734c7f35da41e5987d3ea197ef27441d85ea";
    hash = "sha256-iqz8HeBFaZ7NilTdXql9VRUKE9eww6TogHzUjHmTKt4=";
  };

  npmDepsHash = "sha256-HACKPGNJp2L9UiPuGteFmR8YhTJGqSLZ/zWEFnpNX8k=";
  npmFlags = [
    "--omit=optional"
    "--ignore-scripts"
  ];

  nativeBuildInputs = [
    bun
    makeWrapper
  ];

  buildPhase = ''
    runHook preBuild
    bun build src/index.ts --target=node --outdir=dist --entry-naming='[dir]/[name].js'
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    export HOME=$(mktemp -d)
    bun test src/
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 dist/index.js $out/share/amp-acp/index.js
    makeWrapper ${lib.getExe nodejs} $out/bin/amp-acp \
      --add-flags "$out/share/amp-acp/index.js"
    runHook postInstall
  '';

  meta = {
    description = "ACP adapter bridging Amp Code to Agent Client Protocol clients";
    homepage = "https://github.com/tao12345666333/amp-acp";
    license = lib.licenses.asl20;
    mainProgram = "amp-acp";
    platforms = lib.platforms.unix;
  };
})
