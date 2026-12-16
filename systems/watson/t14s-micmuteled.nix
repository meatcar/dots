{
  pkgs,
  config,
  lib,
  ...
}:
let
  cfg = config.services.t14-micmuteled;
  uid = toString cfg.userId;
  session = "user@${uid}.service";
  # OpenFile separates the path and descriptor name with a colon.
  brightness = lib.replaceStrings [ ":" ] [ "\\x3a" ] cfg.ledBrightness;
in
{
  options.services.t14-micmuteled = {
    enable = lib.mkEnableOption "ThinkPad LED for the default microphone's mute state";
    ledBrightness = lib.mkOption {
      type = lib.types.str;
      default = "/sys/class/leds/platform::micmute/brightness";
      description = "Sysfs brightness attribute of the microphone mute LED";
    };
    userId = lib.mkOption {
      type = lib.types.int;
      default = 1000;
      description = "UID of the user running PipeWire";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.t14-micmuteled = {
      description = "Follow the default PipeWire microphone on the ThinkPad mute LED";
      after = [ session ];
      partOf = [ session ];
      wantedBy = [ session ];
      environment = {
        XDG_RUNTIME_DIR = "/run/user/${uid}";
        PULSE_SERVER = "unix:/run/user/${uid}/pulse/native";
      };
      serviceConfig = {
        # Pass just the brightness descriptor. The audio client runs as the user.
        OpenFile = "${brightness}:micmute";
        User = uid;
        ExecStart = lib.getExe pkgs.t14-micmuteled;
        Restart = "on-failure";
        RestartSec = 5;
        NoNewPrivileges = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
      };
    };
  };
}
