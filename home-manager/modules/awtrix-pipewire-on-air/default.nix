{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  package = inputs.awtrix-pipewire-on-air.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  home.packages = [ package ];

  systemd.user.services.awtrix-pipewire-on-air = {
    Unit = {
      Description = "PipeWire microphone ON AIR indicator";
      After = [ "pipewire.service" ];
      Requires = [ "pipewire.service" ];
    };
    Service = {
      ExecStart = "${package}/bin/awtrix-pipewire-on-air";
      Environment = [
        "PATH=${
          lib.makeBinPath [
            pkgs.pipewire
            pkgs.jq
          ]
        }"
      ];
      Restart = "always";
      # The display can be powered off for days. Retry briefly on a transient
      # failure, then slow down while its .local name remains unavailable.
      RestartSec = 5;
      RestartSteps = 5;
      RestartMaxDelaySec = "5min";
      TimeoutStopSec = 15;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
