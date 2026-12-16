{
  config,
  lib,
  pkgs,
  ...
}:
let
  sleep-smoke = pkgs.writeShellApplication {
    name = "sleep-smoke";
    runtimeInputs = [
      config.systemd.package
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.util-linux
    ];
    text = builtins.readFile ./sleep-smoke.sh;
  };
  hibernate-prep = pkgs.writeShellApplication {
    name = "hibernate-prep";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./hibernate-prep.sh;
  };
in
{
  environment.systemPackages = [ sleep-smoke ];

  environment.etc."systemd/system-sleep/50-hibernate-prep".source = lib.getExe hibernate-prep;

  # NOTE: hybrid-sleep writes an image on every sleep (~60s entry); 7.2.2-7.2.8 hung there.
  # Suspend at once, and write the image only after a delay on battery.
  services.logind.settings.Login = {
    SleepOperation = "suspend-then-hibernate suspend";
    HandleLidSwitch = "sleep";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
    HandleSuspendKey = "sleep";
    HandlePowerKey = "sleep";
    HandlePowerKeyLongPress = "poweroff";
  };

  systemd.sleep.settings.Sleep = {
    HibernateDelaySec = "2h";
    HibernateOnACPower = false;
  };

  # Target a 4 GiB hibernation image (https://docs.kernel.org/power/swsusp.html).
  # NOTE: default 2/5 of RAM (~12.8 GiB) hit ENOMEM and took ~98s to enter sleep,
  # while 0 squeezed free RAM to 0 kB for ~60s, tripped kswapd0 page allocation
  # failures in zswap_shrinker_scan, and caused a massive swap-in storm on wake.
  systemd.tmpfiles.rules = [ "w /sys/power/image_size - - - - 4294967296" ];
}
