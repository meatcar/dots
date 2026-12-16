{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The CLI installed by Ardia is also called "ardia". Always launch the browser.
  browser = "${config.home.profileDirectory}/bin/ardia";
  icon = "${config.home.path}/share/icons/hicolor/256x256/apps/ardia.png";
  privateData = "${config.xdg.dataHome}/ardia/private";

  desktop = args: {
    source = "${pkgs.makeDesktopItem args}/share/applications/${args.name}.desktop";
  };

  ampLauncher = pkgs.writeShellApplication {
    name = "ardia-amp";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.libnotify
    ];
    text = builtins.readFile ./ardia-amp.sh;
  };

  # Ardia names non-default Chromium directories after the stable profile ID.
  appId = app: "chrome-ampcode.com__-${lib.replaceStrings [ " " ] [ "_" ] app.profile}";
  amp = {
    personal = {
      label = "Personal";
      profile = "Default";
      workspace = "me";
    };
    work = {
      label = "Alipes";
      profile = "Profile p-mxqd5dmgxxh8-n";
      workspace = "work";
    };
  };
in
{
  # Keep one Junction slot. Ardia handles profile selection for ordinary links.
  xdg.dataFile = {
    "applications/ardia.desktop" = desktop {
      name = "ardia";
      desktopName = "Ardia";
      exec = "${browser} %U";
      inherit icon;
      startupWMClass = "ardia";
      categories = [
        "Network"
        "WebBrowser"
      ];
      mimeTypes = [
        "text/html"
        "application/xhtml+xml"
        "x-scheme-handler/http"
        "x-scheme-handler/https"
        # Otherwise xdg-settings appends MimeType to the private action when
        # Ardia registers a calendar handler, replacing the managed symlink.
        "x-scheme-handler/webcal"
      ];
      actions.new-private-window = {
        name = "New Private Window";
        exec = ''${browser} --ardia-shell=webui --no-first-run --no-default-browser-check "--user-data-dir=${privateData}" --incognito %U'';
      };
    };
  }
  // lib.mapAttrs' (
    account: app:
    let
      id = appId app;
    in
    lib.nameValuePair "applications/${id}.desktop" (desktop {
      name = id;
      desktopName = "Amp (Ardia · ${app.label})";
      exec = ''${lib.getExe ampLauncher} "${browser}" "${app.profile}"'';
      icon = "amp-ardia-${account}";
      startupWMClass = id;
      categories = [ "Development" ];
      keywords = [
        "AmpCode"
        "ampcode.com"
        "Ardia"
        app.label
      ];
    })
  ) amp
  // lib.mapAttrs' (
    account: _:
    let
      base = config.xdg.dataFile."icons/hicolor/512x512/apps/amp-desktop-${account}.png".source;
    in
    lib.nameValuePair "icons/hicolor/256x256/apps/amp-ardia-${account}.png" {
      source = pkgs.runCommand "amp-ardia-${account}.png" { nativeBuildInputs = [ pkgs.imagemagick ]; } ''
        magick ${base} -resize 256x256 \( ${icon} -resize 104x104 \) \
          -gravity southeast -composite "png:$out"
      '';
    }
  ) amp;

  xdg.configFile."niri/extra-config.kdl".text = lib.mkAfter (
    lib.concatMapStrings (app: ''
      window-rule {
          match app-id=r#"^${lib.escapeRegex (appId app)}$"#
          open-on-workspace "${app.workspace}"
      }
    '') (builtins.attrValues amp)
  );
}
