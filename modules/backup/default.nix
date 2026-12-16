{
  config,
  lib,
  pkgs,
  ...
}:
let
  backupName = "persist";
  maintenanceName = "${backupName}-maintenance";
  timemachineCacheDir = "/var/cache/restic-timemachine";
  timemachineSavedDir = "/var/lib/restic-timemachine";
  restic-job = pkgs.writeShellApplication {
    name = "restic-job";
    text = lib.replaceStrings [ "@backupNames@" ] [ backupName ] (builtins.readFile ./restic-job.sh);
  };
  restic-redu = pkgs.writeShellApplication {
    name = "restic-redu";
    runtimeInputs = [
      pkgs.redu
      pkgs.restic
    ];
    text =
      lib.replaceStrings
        [ "@environmentFile@" "@cacheDir@" ]
        [ config.age.secrets.resticPersistEnvironment.path "/var/cache/restic-backups-${backupName}" ]
        (builtins.readFile ./restic-redu.sh);
  };
  cachedir-tag = pkgs.writeShellApplication {
    name = "cachedir-tag";
    runtimeInputs = [ pkgs.coreutils ];
    text = builtins.readFile ./cachedir-tag.sh;
  };
  restic-purge-excluded = pkgs.writeShellApplication {
    name = "restic-purge-excluded";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      restic-job
      systemd
    ];
    text = builtins.readFile ./restic-purge-excluded.sh;
  };
in
{
  age.secrets.resticPersistEnvironment = {
    file = ../../secrets/resticPersistEnvironment.age;
    mode = "0400";
  };

  environment.systemPackages = [
    pkgs.restic
    pkgs.redu
    restic-job
    restic-redu
    cachedir-tag
    restic-purge-excluded
    (pkgs.writeShellApplication {
      name = "restic-timemachine";
      runtimeInputs = with pkgs; [
        bash
        coreutils
        delta
        diffutils
        findutils
        fzf
        gnused
        jq
        restic-job
      ];
      text =
        lib.replaceStrings
          [ "@backupNames@" "@cacheDir@" "@savedDir@" ]
          [ backupName timemachineCacheDir timemachineSavedDir ]
          (builtins.readFile ./restic-timemachine.sh);
    })
  ];

  environment.persistence."/persist".directories = [
    {
      directory = "/var/cache/restic-backups-${backupName}";
      mode = "0700";
    }
    {
      directory = timemachineCacheDir;
      mode = "0700";
    }
    {
      directory = timemachineSavedDir;
      mode = "0700";
    }
  ];

  services.restic.backups.${backupName} = {
    environmentFile = config.age.secrets.resticPersistEnvironment.path;
    paths = [ "/persist" ];
    exclude = [
      "/persist/home/meatcar/.local/share/Steam/steamapps"
      # NOTE: `.cache/*`, not `.cache/`: restic can't re-include inside an excluded dir
      "/persist/home/meatcar/.cache/*"
      "!/persist/home/meatcar/.cache/spotifyd"
      "!/persist/home/meatcar/.cache/spotify-player"
      "/persist/home/meatcar/.config/zen/*/startupCache"
      "/persist/home/meatcar/.config/zen/*/shader-cache"
      "/persist/home/meatcar/.config/zen/*/minidumps"
      "/persist/home/meatcar/.config/zen/*/crashes"
      "/persist/home/meatcar/.local/share/containers/storage"
      "/persist/git/hub/alipes/emdashsociety25/dumps"
      "/persist/home/meatcar/.local/share/zed/extensions"
      "/persist/home/meatcar/.local/share/zed/languages"
      "/persist/home/meatcar/.local/share/zed/node"
      "/persist/home/meatcar/.local/share/zed/copilot"
      "/persist/home/meatcar/.local/share/zed/prettier"
      "/persist/home/meatcar/.local/share/flatpak"
      "/persist/home/meatcar/.local/share/Paradox Interactive"
      "/persist/home/meatcar/.local/share/nvim"
      "/persist/home/meatcar/.local/share/claude"
      "/persist/home/meatcar/.local/share/com.pais.handy/models"
      "/persist/home/meatcar/.local/share/com.pais.handy/CacheStorage"
      "/persist/home/meatcar/.local/share/com.pais.handy/WebKitCache"
      "/persist/home/meatcar/.local/share/opencode/bin"
      "/persist/home/meatcar/Downloads/vms"
      "/persist/home/meatcar/Downloads/AM-builder-list"
      "/persist/home/meatcar/.npm"
      "/persist/home/meatcar/.paradoxlauncher"
      "/persist/home/meatcar/.agentsview/sessions.db*"
      "/persist/home/meatcar/.agentsview/*.lock"
      "/persist/home/meatcar/.agentsview/daemon.*.json"
      "/persist/home/meatcar/.agentsview/debug.log"
      "/persist/git/hub/alipes/brt24/brt24-default/debug-artifacts/s3/backup/2026-02-brt.org-bucket/downloads"
      "/persist/home/meatcar/.local/share/Trash"
      "/persist/home/meatcar/.local/share/baloo"
      "/persist/home/meatcar/.local/share/bottles/runners"
      "/persist/home/meatcar/.local/share/bottles/templates"
      "/persist/home/meatcar/.local/share/Steam/appcache"
      "/persist/home/meatcar/.local/share/Steam/package"
      "/persist/home/meatcar/.local/share/Steam/steamrt64"
      "/persist/home/meatcar/.local/share/Steam/ubuntu12_32"
      "/persist/home/meatcar/.local/share/Steam/ubuntu12_64"
      "/persist/home/meatcar/.vscode/extensions"
      "/persist/home/meatcar/.codex/packages"
      "/persist/home/meatcar/.codex/.tmp"
      "/persist/home/meatcar/.t3/tools"
      "/persist/home/meatcar/.t3/caches"
      "/persist/home/meatcar/.t3/scratch"
      "/persist/home/meatcar/.t3/userdata/logs"
      "/persist/home/meatcar/.config/**/Cache"
      "/persist/home/meatcar/.config/**/Code Cache"
      "/persist/home/meatcar/.config/**/GPUCache"
      "/persist/home/meatcar/.config/**/GPUPersistentCache"
      "/persist/home/meatcar/.config/**/Service Worker/CacheStorage"
      "/persist/home/meatcar/.config/**/Service Worker/ScriptCache"
      "/persist/home/meatcar/.config/**/*ShaderCache"
      "/persist/home/meatcar/.config/**/Dawn*Cache"
      "/persist/home/meatcar/.config/**/component_crx_cache"
      "/persist/home/meatcar/.config/Code/CachedExtensionVSIXs"
      "/persist/home/meatcar/.mozilla/firefox/*/minidumps"
      "/persist/home/meatcar/.mozilla/firefox/Crash Reports"
      "/persist/git/**/.chrome-session/**/Cache"
      "/persist/git/**/.chrome-session/**/Code Cache"
      "/persist/git/**/.chrome-session/**/GPUCache"
      "/persist/git/**/.chrome-session/**/Service Worker/CacheStorage"
      "/persist/git/**/.cache/platformio"
      "/persist/git/go/.cache"
      "/persist/git/go/pkg/mod"
      "/persist/git/hub/alipes/gcp-elanco-channel-nick-bucket"
      "/persist/root/.cache"

      "node_modules"
      ".next"
      ".terraform"
      ".turbo"
      ".venv"
      "__pycache__"
      ".pytest_cache"
      ".amp/in"
      ".pio"
      ".pnpm-store"
      ".terragrunt-cache"
      ".Trash-1000"
      ".git/objects/.tmp*"
      ".git/objects/pack/tmp_pack_*"
      # SQLite WAL shared-memory indexes: regenerated on open, vanish mid-scan (restic exit 3)
      "*.sqlite-shm"
      "*.db-shm"

      "/persist/var/lib/private/ollama/models"
      "/persist/var/lib/libvirt/images"
      "/persist/var/lib/libvirt/qemu/dump"
      "/persist/var/lib/libvirt/qemu/ram"
      "/persist/var/lib/libvirt/qemu/save"
      "/persist/var/lib/systemd/random-seed"
      "/persist/var/cache"
      "/persist/docker/image"
      "/persist/docker/overlay2"
      "/persist/var/lib/docker/image"
      "/persist/var/lib/docker/overlay2"
      "/persist${timemachineSavedDir}"
    ];
    extraBackupArgs = [
      "--exclude-caches"
      "--retry-lock 2h"
      "--tag plan:${backupName}"
      "--tag created-by:watson"
    ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };

  systemd.services."restic-backups-${backupName}" = {
    unitConfig = {
      OnSuccess = [ "restic-${backupName}-forget.service" ];
      RequiresMountsFor = [
        "/persist"
        "/persist/home"
      ];
    };
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };

  systemd.services."restic-${backupName}-forget" = {
    description = "Apply retention to the ${backupName} Restic snapshots";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment.RESTIC_CACHE_DIR = "/var/cache/restic-backups-${backupName}";
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.age.secrets.resticPersistEnvironment.path;
      CacheDirectory = "restic-backups-${backupName}";
      CacheDirectoryMode = "0700";
      PrivateTmp = true;
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
      ExecStart = "${lib.getExe pkgs.restic} forget --retry-lock 2h --keep-hourly 24 --keep-daily 30 --keep-weekly 8 --keep-monthly 24 --keep-yearly 10 --keep-tag keep:watson-ssd-failure --tag plan:${backupName},created-by:watson --group-by=";
    };
  };

  systemd.services."restic-${maintenanceName}" = {
    description = "Maintain the ${backupName} Restic repository";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = {
      RESTIC_CACHE_DIR = "/var/cache/restic-backups-${backupName}";
    };
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.age.secrets.resticPersistEnvironment.path;
      CacheDirectory = "restic-backups-${backupName}";
      CacheDirectoryMode = "0700";
      PrivateTmp = true;
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
      ExecStart = [
        "${lib.getExe pkgs.restic} unlock"
        "${lib.getExe pkgs.restic} prune --retry-lock 2h --max-unused 10%"
        "${lib.getExe pkgs.restic} check --retry-lock 2h"
      ];
    };
  };

  systemd.timers."restic-${maintenanceName}" = {
    description = "Monthly maintenance for the ${backupName} Restic repository";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-01 00:45:00";
      Persistent = true;
    };
  };
}
