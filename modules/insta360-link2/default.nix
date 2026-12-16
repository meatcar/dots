{ lib, pkgs, ... }:
let
  device = "/dev/v4l/by-id/usb-Insta360_Insta360_Link_2-video-index0";
  sleepTargets = [
    "suspend.target"
    "hibernate.target"
    "hybrid-sleep.target"
    "suspend-then-hibernate.target"
  ];
  enable-tracking = pkgs.writeShellApplication {
    name = "insta360-link2-tracking";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.insta360-linux
    ];
    text = builtins.readFile ./enable-tracking.sh;
  };
in
{
  # Insta360 Link 2 preserves AI tracking across its 10s privacy sleep/wake
  # cycles once latched, so it only needs re-enabling on boot, USB attach,
  # and system resume.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="video4linux", ENV{ID_VENDOR_ID}=="2e1a", ENV{ID_MODEL_ID}=="4c04", ENV{ID_V4L_CAPABILITIES}=="*:capture:*", TAG+="systemd", ENV{SYSTEMD_WANTS}="insta360-link2-tracking.service"
  '';

  systemd.services.insta360-link2-tracking = {
    description = "Enable Insta360 Link 2 AI tracking";
    after = sleepTargets;
    wantedBy = sleepTargets;
    unitConfig.ConditionPathExists = device;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${lib.getExe enable-tracking} ${device}";
    };
  };
}
