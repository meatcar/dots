# DankMaterialShell (dms): bar, launcher, notifications, lock screen, theming.
#
# This file declares what we want from dms. Every negotiation with the rest of
# the world lives in a sibling file, one concern per file. Files headed with
# UPSTREAM(project) exist only because something is missing upstream; each
# header says what to send there, and landing it deletes the file.
{
  pkgs,
  inputs,
  ...
}:
{
  imports = [
    ./lifecycle.nix
    ./idle.nix
    ./tray.nix
    ./darkman-bridge.nix
  ];

  programs.dank-material-shell = {
    enable = true;
    package = import ./dms-shell.nix {
      inherit pkgs inputs;
      inherit (pkgs) quickshell;
    };
    systemd.enable = true;
  };

  home.packages = [
    pkgs.kdePackages.kimageformats
    pkgs.adw-gtk3 # dms sets gtk-theme=adw-gtk3; install it so the lookup resolves
  ];
}
