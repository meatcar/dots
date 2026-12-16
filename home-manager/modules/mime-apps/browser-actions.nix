{
  config,
  osConfig,
  pkgs,
  lib,
  ...
}:
let
  iconTheme = config.gtk.iconTheme;
  heliumBaseIcon =
    pkgs.runCommand "helium-base.png"
      {
        nativeBuildInputs = [
          pkgs.imagemagick
          pkgs.librsvg
        ];
        iconName = "helium";
        themeRoot = lib.optionalString (
          iconTheme != null && iconTheme.package != null
        ) "${iconTheme.package}/share/icons";
        themeName = lib.optionalString (iconTheme != null) iconTheme.name;
        fallbackIcon = "${osConfig.system.path}/share/icons/hicolor/256x256/apps/helium.png";
      }
      ''
        sh ${./resolve-icon.sh}
      '';

  # NOTE: Chromium profiles share one process and one Wayland app-id; separate
  # user data dirs + --class give each profile its own app-id for niri rules.
  # Distinct icon names avoid being shadowed by the active icon theme's `helium`.
  heliumProfiles = {
    helium = {
      name = "Helium (Personal)";
      icon = "helium-personal";
      args = [ ];
      tint = [
        "-channel"
        "RGB"
        "-fill"
        "#985bd3"
        "-colorize"
        "28"
        "+channel"
      ];
    };
    helium-alipes = {
      name = "Helium (Alipes)";
      icon = "helium-alipes";
      args = [
        "--user-data-dir=${config.xdg.configHome}/net.imput.helium-alipes"
        "--profile-directory=Profile 1"
        "--class=helium-alipes"
      ];
      tint = [
        "-modulate"
        "70,60,44"
      ];
    };
  };

  browsers =
    lib.mapAttrs
      (desktopFile: privateFlag: {
        source = "${config.home.path}/share/applications/${desktopFile}";
        inherit privateFlag;
        args = [ ];
        overrides = { };
      })
      {
        "chromium-browser.desktop" = "--incognito";
        "microsoft-edge.desktop" = "--inprivate";
        "com.microsoft.Edge.desktop" = "--inprivate";
        "vivaldi-stable.desktop" = "--incognito";
      }
    // lib.mapAttrs' (
      class: profile:
      lib.nameValuePair "${class}.desktop" {
        source = "${osConfig.system.path}/share/applications/helium.desktop";
        privateFlag = "--incognito";
        inherit (profile) args;
        overrides = {
          Name = profile.name;
          Icon = profile.icon;
          StartupWMClass = class;
        };
      }
    ) heliumProfiles;
in
{
  xdg.dataFile =
    lib.mapAttrs' (
      desktopFile: browser:
      lib.nameValuePair "applications/${desktopFile}" {
        source =
          pkgs.runCommand desktopFile
            {
              nativeBuildInputs = [
                pkgs.python3
                pkgs.desktop-file-utils
              ];
              desktopSource = browser.source;
              inherit (browser) privateFlag;
              execArgs = builtins.toJSON browser.args;
              overrides = builtins.toJSON browser.overrides;
            }
            ''
              python3 ${./browser-actions.py}
              desktop-file-validate "$out"
            '';
      }
    ) browsers
    // lib.mapAttrs' (
      _: profile:
      lib.nameValuePair "icons/hicolor/256x256/apps/${profile.icon}.png" {
        source = pkgs.runCommand "${profile.icon}.png" { nativeBuildInputs = [ pkgs.imagemagick ]; } ''
          magick ${heliumBaseIcon} \
            ${lib.escapeShellArgs profile.tint} "png:$out"
        '';
      }
    ) heliumProfiles;
}
