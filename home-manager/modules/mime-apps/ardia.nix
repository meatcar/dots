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
  data = "${config.xdg.dataHome}/ardia";

  # The GPUI shell ignores --incognito and --app. Each WebUI launcher needs
  # its own user data directory so an existing window can't consume its flags.
  webui =
    dir:
    ''${browser} --ardia-shell=webui --no-first-run --no-default-browser-check "--user-data-dir=${data}/${dir}"'';

  desktop = args: {
    source = "${pkgs.makeDesktopItem args}/share/applications/${args.name}.desktop";
  };

  # Keep the original standalone Amp profile and Wayland ID for Personal.
  amp = {
    personal = {
      label = "Personal";
      directory = "ampcode";
      profile = "Ardia-Amp";
    };
    work = {
      label = "Alipes";
      directory = "ampcode-alipes";
      profile = "Ardia-Amp-Alipes";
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
        exec = "${webui "private"} --incognito %U";
      };
    };
  }
  // lib.mapAttrs' (
    account: app:
    let
      id = "chrome-ampcode.com__-${app.profile}";
    in
    lib.nameValuePair "applications/${id}.desktop" (desktop {
      name = id;
      desktopName = "Amp (Ardia · ${app.label})";
      exec = "${webui "apps/${app.directory}"} --profile-directory=${app.profile} --app=https://ampcode.com/";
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
}
