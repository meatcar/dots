{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  desktop-file-utils,
  makeWrapper,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-core,
  cairo,
  cups,
  dbus,
  expat,
  glib,
  gtk3,
  libgbm,
  libGL,
  libpulseaudio,
  libsecret,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxkbcommon,
  libxrandr,
  nspr,
  nss,
  pango,
  pipewire,
  systemdLibs,
  vulkan-loader,
  wayland,
  xdg-utils,
  commandLineArgs ? [ ],
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "ardia";
  version = "0.2.51";

  src = fetchurl {
    url = "https://github.com/ardia-browser/ardia/releases/download/v${finalAttrs.version}/Ardia-${finalAttrs.version}-linux-x64.tar.xz";
    hash = "sha256-+mrvpR/2urPtmVXJZDXZU2diLowMl0ZnX54V+/dlikg=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    desktop-file-utils
    makeWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-core
    cairo
    cups
    dbus
    expat
    glib
    gtk3
    libgbm
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxkbcommon
    libxrandr
    nspr
    nss
    pango
    stdenv.cc.cc.lib
    systemdLibs
  ];

  # Chromium and the GPUI shell must share the bundled Wayland client.
  autoPatchelfFlags = [ "--preserve-origin" ];
  appendRunpaths = map (pkg: "${lib.getLib pkg}/lib") [
    gtk3
    libGL
    libpulseaudio
    libsecret
    pipewire
    vulkan-loader
    wayland
  ];
  dontWrapGApps = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/share"
    mv lib "$out/"
    mv share/{applications,icons} "$out/share/"
    # Use GTK and report a package-managed install to Ardia's update UI.
    rm "$out/lib/ardia/"{libqt5_shim.so,libqt6_shim.so,ardia-update-verify,linux-update.pem}
    install -m755 ${./ardia-update.sh} "$out/lib/ardia/ardia-update"

    # Apply browser flags after the launcher has dispatched optional CLI commands.
    substituteInPlace "$out/lib/ardia/ardia-launch" \
      --replace-fail 'exec "$browser"' ${lib.escapeShellArg ''exec "$browser" ${lib.escapeShellArgs commandLineArgs}''}

    desktop-file-validate "$out"/share/applications/*.desktop

    runHook postInstall
  '';

  postFixup = ''
    makeWrapper "$out/lib/ardia/ardia-launch" "$out/bin/ardia" \
      "''${gappsWrapperArgs[@]}" \
      --prefix PATH : ${lib.makeBinPath [ xdg-utils ]} \
      --set CHROME_WRAPPER ardia
  '';

  meta = {
    description = "Chromium browser with a sidebar and built-in uBlock Origin";
    homepage = "https://ardia.dev";
    license = lib.licenses.gpl3Only;
    mainProgram = "ardia";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
