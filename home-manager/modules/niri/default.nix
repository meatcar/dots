{
  config,
  pkgs,
  lib,
  ...
}:
let
  ghostty = config.programs.ghostty.package;
  fmExe =
    if config.me.fileManager == "dolphin" then
      "${pkgs.kdePackages.dolphin}/bin/dolphin"
    else
      lib.getExe pkgs.nautilus;
  annotate-screenshot = pkgs.writeShellApplication {
    name = "annotate-screenshot";
    runtimeInputs = with pkgs; [
      coreutils
      satty
      libnotify
      wl-clipboard
    ];
    text = builtins.readFile ./annotate-screenshot.sh;
  };
  screen-record = pkgs.writeShellApplication {
    name = "screen-record";
    runtimeInputs = with pkgs; [
      wf-recorder
      slurp
      ffmpeg
      wl-clipboard
      libnotify
    ];
    text = builtins.readFile ./screen-record.sh;
  };
  float-follow = pkgs.writeShellApplication {
    name = "niri-float-follow";
    runtimeInputs = [ pkgs.jq ];
    text = builtins.readFile ./float-follow.sh;
  };
  focus-mode = pkgs.writeShellApplication {
    name = "niri-focus-mode";
    runtimeInputs = [ pkgs.jq ];
    runtimeEnv.FOCUS_MODE_RULES = "${./focus-mode.kdl}";
    text = builtins.readFile ./focus-mode.sh;
  };
  # Keep the keybind and the label passed to the notification in sync.
  recordKey = "Mod+Alt+Print";
in
{
  imports = [
    ../wayland
    ../fuzzel
    ../file-manager
    ../dms # shell/bar/gui
  ];
  home.packages =
    (with pkgs; [
      # swaylock
      fuzzel
      # swww
      # waypaper
      xwayland-satellite
    ])
    ++ [
      annotate-screenshot
      pkgs.satty
      screen-record
    ];
  xdg.configFile."satty/config.toml".text = ''
    [general]
    early-exit = false
    copy-command = "${pkgs.wl-clipboard}/bin/wl-copy --type image/png"
  '';
  xdg.dataFile."kio/servicemenus/annotate-screenshot.desktop" =
    lib.mkIf (config.me.fileManager == "dolphin")
      {
        executable = true;
        text = ''
          [Desktop Entry]
          Type=Service
          MimeType=image/png;
          Actions=annotate;
          X-KDE-Priority=TopLevel
          X-KDE-Protocols=file
          X-KDE-RequiredNumberOfUrls=1

          [Desktop Action annotate]
          Name=Annotate screenshot
          Icon=satty
          Exec=${lib.getExe annotate-screenshot} %f
        '';
      };
  xdg.dataFile."nautilus/scripts/Annotate screenshot" =
    lib.mkIf (config.me.fileManager == "nautilus")
      {
        executable = true;
        text = ''
          #!${pkgs.runtimeShell}
          exec ${lib.getExe annotate-screenshot} "$@"
        '';
      };
  # dbus.packages for the file manager lives in ../file-manager
  xdg.configFile."xdg-desktop-portal/niri-portals.conf".text = ''
    [preferred]
    default=gnome;gtk
    org.freedesktop.impl.portal.Access=gtk
    org.freedesktop.impl.portal.Notification=gtk
    org.freedesktop.impl.portal.Settings=gnome
    org.freedesktop.impl.portal.Secret=gnome-keyring
    ${lib.optionalString (
      config.me.fileManager == "dolphin"
    ) "org.freedesktop.impl.portal.FileChooser=kde"}
  '';
  systemd.user.services.niri-float-follow = {
    Unit = {
      Description = "Keep floating niri windows on the active workspace";
      After = [ "niri.service" ];
      BindsTo = [ "niri.service" ];
    };
    Service = {
      ExecStart = lib.getExe float-follow;
      Restart = "on-failure";
    };
    Install.WantedBy = [ "niri.service" ];
  };
  # services.swww.enable = true;
  programs.fuzzel.settings.main.launch-prefix = "niri msg action spawn --";
  programs.fuzzel.settings.main.terminal = "${lib.getExe ghostty}";
  xdg.configFile."niri/config.kdl".text = ''
    // We establish defaults
    ${builtins.readFile ./config.kdl}
    // then override with custom settings
    include "extra-config.kdl"
    // dms provides gui controls for these settings
    include optional=true "dms/alttab.kdl"
    include optional=true "dms/binds.kdl"
    include optional=true "dms/colors.kdl"
    include optional=true "dms/cursor.kdl"
    include optional=true "dms/input.kdl"
    include optional=true "dms/layout.kdl"
    include optional=true "dms/outputs.kdl"
    include optional=true "dms/windowrules.kdl"
    include optional=true "dms/wpblur.kdl"
    // last, so focus mode overrides every other opacity and shadow rule
    include optional=true "focus-mode.kdl"
  '';
  xdg.configFile."niri/extra-config.kdl".text = ''
    xwayland-satellite { path "${lib.getExe pkgs.xwayland-satellite}"; }
    // NOTE: Electron uses basic_text (plaintext) secret storage unless the desktop list names GNOME.
    environment { XDG_CURRENT_DESKTOP "niri:GNOME"; }
    spawn-at-startup "${pkgs.dbus}/bin/dbus-update-activation-environment" "--systemd" "WAYLAND_DISPLAY" "XDG_CURRENT_DESKTOP"
    binds {
      Mod+Return repeat=false hotkey-overlay-title="Terminal" { spawn "${lib.getExe ghostty}" "+new-window" "--working-directory=home"; }
      Mod+Shift+Return repeat=false hotkey-overlay-title="Terminal (inherit cwd)" { spawn "${lib.getExe ghostty}" "+new-window"; }
      Mod+Shift+Space repeat=false hotkey-overlay-title="1Password" { spawn "${lib.getExe config.programs._1password-gui.package}" "--quick-access" "--ozone-platform=wayland"; }
      Mod+E hotkey-overlay-title="Files" { spawn "${fmExe}"; }
      Mod+Shift+S repeat=false hotkey-overlay-title="Mirror screen" { spawn-sh "$output=$(niri msg --json focused-output | jq -r '.name') ${pkgs.wl-mirror}/bin/wl-mirror \"$output\""; }
      Mod+D repeat=false hotkey-overlay-title="Focus mode: pin this window / off" { spawn "${lib.getExe focus-mode}"; }
      Mod+Ctrl+Print repeat=false hotkey-overlay-title="Annotate latest screenshot" { spawn "${lib.getExe annotate-screenshot}"; }
      ${recordKey} repeat=false hotkey-overlay-title="Screen record (start/stop)" { spawn "${screen-record}/bin/screen-record" "-g" "-k" "${recordKey}"; }
    }
  '';
}
