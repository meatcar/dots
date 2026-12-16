{
  lib,
  stdenvNoCC,
  amp-acp,
  nodejs,
  openssh,
  gnutar,
  coreutils,
  makeWrapper,
}:
stdenvNoCC.mkDerivation {
  pname = "t3-sync-amp-acp";
  inherit (amp-acp) version;

  dontUnpack = true;
  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/share/t3-sync-amp-acp"
    install -Dm644 ${./patch-t3-settings.mjs} "$out/share/t3-sync-amp-acp/patch-t3-settings.mjs"
    install -Dm644 ${./amp-acp.sh} "$out/share/t3-sync-amp-acp/amp-acp.sh"
    install -Dm755 ${./remote-install.sh} "$out/share/t3-sync-amp-acp/remote-install.sh"
    substitute ${./t3-sync-amp-acp.sh} "$out/bin/t3-sync-amp-acp" \
      --replace-fail '@bundle@' '${amp-acp}/share/amp-acp/index.js' \
      --replace-fail '@patcher@' "$out/share/t3-sync-amp-acp/patch-t3-settings.mjs" \
      --replace-fail '@remoteInstall@' "$out/share/t3-sync-amp-acp/remote-install.sh" \
      --replace-fail '@node@' '${lib.getExe nodejs}' \
      --replace-fail '@version@' '${amp-acp.version}'
    chmod 755 "$out/bin/t3-sync-amp-acp"
    wrapProgram "$out/bin/t3-sync-amp-acp" \
      --prefix PATH : ${
        lib.makeBinPath [
          openssh
          gnutar
          coreutils
        ]
      }
    runHook postInstall
  '';

  meta = {
    description = "Sync pinned amp-acp bundle and T3 Code acpRegistry_amp settings locally or over SSH";
    mainProgram = "t3-sync-amp-acp";
    platforms = lib.platforms.unix;
  };
}
