{ inputs, pkgs, ... }:
{
  imports = [ inputs.bw-broker.homeManagerModules.default ];

  services.bw-broker = {
    enable = true;
    email = "denysp@alipes.com";
    unlockTimeout = 900;
    systemUnlock = true;
  };

  # TODO: move to a gtk/gnome package. Needed for pinentry-gnome3
  dbus.packages = [ pkgs.gcr_3 ];
  home.packages = [
    pkgs.pinentry-gnome3
  ];
}
