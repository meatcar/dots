{
  pkgs,
  lib,
  nixpkgs-unstable,
  ...
}:
let
  # NOTE: 2.12+ fixes inverted prepare checks that break /api/v1/alarm_log on 2.10.
  # see https://github.com/netdata/netdata/pull/23545
  upstream = nixpkgs-unstable.netdata;
  # NOTE: go.d runs ndsudo from its build-time PluginsDir, the cached store
  # path where ndsudo is not setuid. Rebuild only go.d, pointed at the setuid
  # wrapper dir the NixOS module manages. The rest matches upstream's ldflags.
  buildinfo = {
    Version = "v${upstream.version}";
    NetdataBinDir = "${upstream}/bin";
    PluginsDir = "/var/lib/netdata/ndsudo";
    UserConfigDir = "/etc/netdata";
    StockConfigDir = "${upstream}/share/netdata/conf.d";
    CacheDir = "/var/cache/netdata";
    VarLibDir = "/var/lib/netdata";
    LogDir = "/var/log/netdata";
  };
  godplugin = nixpkgs-unstable.stdenv.mkDerivation {
    pname = "netdata-godplugin";
    inherit (upstream) version src patches;
    nativeBuildInputs = [ nixpkgs-unstable.go ];
    env = {
      CGO_ENABLED = "0";
      GOFLAGS = "-trimpath";
      GOPROXY = "file://${upstream.netdata-go-modules}";
      GOSUMDB = "off";
      GOTOOLCHAIN = "local";
    };
    buildPhase = ''
      runHook preBuild
      export GOCACHE=$TMPDIR/go-cache GOPATH=$TMPDIR/go
      # NOTE: go ignores -X for unknown names; fail on drift from upstream's list.
      diff -u \
        <(grep -o 'BUILDINFO_PKG}\.[A-Za-z]*' packaging/cmake/Modules/NetdataGoTools.cmake | cut -d. -f2 | sort -u) \
        <(printf '%s\n' ${lib.escapeShellArgs (lib.attrNames buildinfo)} | sort)
      cd src/go
      go build -buildvcs=false -o godplugin -ldflags "-s -w ${
        lib.concatStringsSep " " (
          lib.mapAttrsToList (
            name: value: "-X github.com/netdata/netdata/go/plugins/pkg/buildinfo.${name}=${value}"
          ) buildinfo
        )
      }" ./cmd/godplugin
      grep -qF ${buildinfo.PluginsDir} godplugin
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -Dm555 godplugin "$out/libexec/netdata/plugins.d/godplugin"
      runHook postInstall
    '';
  };
  netdata = pkgs.symlinkJoin {
    name = "${upstream.name}-with-ndsudo";
    paths = [ upstream ];
    postBuild = ''
      ln -sf ${godplugin}/libexec/netdata/plugins.d/godplugin "$out/libexec/netdata/plugins.d/godplugin"
      ln -s godplugin "$out/libexec/netdata/plugins.d/go.d.plugin"
      mv "$out/libexec/netdata/plugins.d/ndsudo" "$out/libexec/netdata/plugins.d/ndsudo.org"
      ln -s /var/lib/netdata/ndsudo/ndsudo "$out/libexec/netdata/plugins.d/ndsudo"
    '';
    passthru = upstream.passthru // {
      withNdsudo = true;
    };
    inherit (upstream) meta;
  };
in
{
  services.netdata = {
    enable = true;
    enableAnalyticsReporting = false;
    package = netdata;
    extraNdsudoPackages = [
      pkgs.nvme-cli
      pkgs.smartmontools
    ];
    config = {
      # disk backlog is meaningless on NVMe/dm; stock alert is silent but
      # still flaps constantly, tripping cloud's misconfigured-alert detector.
      # the memory three are replaced in health.d/severe.conf; disabling by name
      # lets upstream keep adding to ram.conf/swap.conf
      health."enabled alarms" = "!10min_disk_backlog !oom_kill !ram_available !used_swap *";
      # anomaly detection only flagged routine desktop events; not worth its memory
      ml.enabled = "no";
      plugins = {
        tc = "no"; # no traffic shaping on this laptop
        freeipmi = "no"; # no BMC
        "charts.d" = "no"; # legacy bash collectors, all superseded by go.d
        "python.d" = "no"; # legacy Python collectors, all superseded by go.d
        nfacct = "no"; # no NFACCT objects, and unwrapped so no CAP_NET_ADMIN
        ioping = "no"; # no ioping targets are configured
        perf = "no"; # blocked by this kernel's perf_event restrictions
        "logs-management" = "no"; # systemd-journal.plugin provides journal access
        statsd = "no"; # no local StatsD clients
      };
    };
    configDir = {
      # scripts.d logs a watch error every minute if its config dir is absent
      "scripts.d" = pkgs.emptyDirectory;
      "go.d/sd/net_listeners.conf" = ./net-listeners.conf;
      "health.d/sensors.conf" = ./health.d/sensors.conf;
      "health.d/severe.conf" = ./health.d/severe.conf;
      "health.d/smart.conf" = ./health.d/smart.conf;
      "health.d/space-audit.conf" = ./health.d/space-audit.conf;
      "health.d/systemdunits.conf" = ./health.d/systemdunits.conf;
      "health_alarm_notify.conf" = ./health_alarm_notify.conf;
    };
  };

  # NOTE: ndsudo calls setgid(0); the 26.05 module's bounding set omits it.
  # TODO: drop once the stable module adds CAP_SETGID under withNdsudo, as unstable does.
  systemd.services.netdata.serviceConfig.CapabilityBoundingSet = [ "CAP_SETGID" ];

  # netdata's sys_class_power_supply collector has no per-device exclude.
  # The Lenovo TrackPoint Keyboard II HID battery returns ENODATA when idle,
  # debugfs.plugin has no per-collector configuration, and this kernel does not
  # expose two zswap counters. apps.plugin races short-lived /proc entries, and
  # alarm-notify intentionally rejects initial CLEAR transitions with exit 1.
  # Drop only these expected lines at the journal layer.
  systemd.services.netdata.serviceConfig.LogFilterPatterns = [
    "~Cannot read file '/sys/class/power_supply/hid-0003:17EF:60EE"
    "~Cannot read file /sys/kernel/debug/zswap/(same_filled_pages|duplicate_entry)"
    "~Cannot process /proc/[0-9]+/(cmdline|io|limits|status)"
    "~SPAWN SERVER: child .*alarm-notify.sh.*'CLEAR' '(UNINITIALIZED|UNDEFINED)'"
  ];

  systemd.tmpfiles.rules = [
    "f /var/log/netdata/aclk.log 0640 netdata netdata - -"
  ];

  networking.firewall.interfaces."tailscale0".allowedTCPPorts = [ 19999 ];
}
