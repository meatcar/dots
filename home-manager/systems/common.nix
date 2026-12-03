{
  config,
  lib,
  pkgs,
  nixpkgs-unstable,
  ...
}:
let
  userPath = lib.concatStringsSep ":" (
    [ "${config.home.profileDirectory}/bin" ]
    ++ config.home.sessionPath
    ++ [
      "/run/wrappers/bin"
      "/run/current-system/sw/bin"
      "/etc/profiles/per-user/${config.home.username}/bin"
      "/nix/var/nix/profiles/default/bin"
      "/usr/local/bin"
      "/usr/bin"
      "/bin"
    ]
  );
in
{
  imports = [
    ./cli.nix
    ../modules/me.nix
    ../modules/nix.nix
    ../modules/1password/packages.nix
    ../modules/git
    ../modules/hunk
    ../modules/jujutsu
    ../modules/glow
    ../modules/tmux
    ../modules/neovim
    ../modules/lf
    ../modules/vifm
    # ../modules/weechat
    # ../modules/clojure
    # ../modules/emacs
    # ../modules/nnn
    # ../modules/kakoune
    ../modules/helix
    ../modules/nix-index
    # ../modules/docker
    ../modules/podman
    ../modules/npm
    ../modules/bun
    # ../modules/junction
    ../modules/audio-record
  ];

  config = {
    home.packages =
      with pkgs;
      [
        htop
        imgcat
        p7zip-rar

        # dev
        entr
        mosh
        jq
        fx
        openssl
        q # dns query tool
      ]
      ++ [
        # FIXME: fails to build from stable, use unstable for now
        nixpkgs-unstable.devenv
      ];

    xdg = {
      localBinInPath = true;
      # NOTE: 90 sorts after NixOS's /etc/environment.d/50-systemd-path.conf.
      configFile."environment.d/90-home-manager-path.conf".text = "PATH=${userPath}\n";
    };
    home.sessionPath = [ "${config.home.homeDirectory}/bin" ];
    home.activation = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      setSystemdUserPath = lib.hm.dag.entryBetween [ "reloadSystemd" ] [ "linkGeneration" ] ''
        runtimeDir="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        if [ -S "$runtimeDir/bus" ]; then
          run env XDG_RUNTIME_DIR="$runtimeDir" ${pkgs.systemd}/bin/systemctl --user set-environment ${lib.escapeShellArg "PATH=${userPath}"}
        fi
      '';
      # NOTE: dbus-broker silently skips service dirs missing at scan time, and its
      # inotify mask carries no IN_CREATE, so symlinked-in service files are never
      # noticed either. Impermanence guarantees both at boot. Reload is config-only.
      reloadDbusServices = lib.hm.dag.entryAfter [ "linkGeneration" "installPackages" ] ''
        runtimeDir="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        if [ -S "$runtimeDir/bus" ]; then
          run env XDG_RUNTIME_DIR="$runtimeDir" ${pkgs.systemd}/bin/systemctl --user reload dbus.service \
            || echo "warning: could not reload the session bus; D-Bus activation of new apps needs a re-login" >&2
        fi
      '';
    };
    home.sessionVariables = {
      NOTES_DIR = "~/Sync/notes";
    };
    # Let Home Manager install and manage itself.
    programs.home-manager.enable = true;
    programs.bash = {
      enableCompletion = true;
      enableVteIntegration = true;
    };
    programs.lsd.enable = true;
    programs.pay-respects.enable = true;

    xdg.systemDirs.data = lib.mkIf pkgs.stdenv.hostPlatform.isLinux [
      "${config.home.homeDirectory}/.nix-profile/share/applications"
    ];

    xdg.mime.enable = pkgs.stdenv.hostPlatform.isLinux;
    xdg.mimeApps.enable = pkgs.stdenv.hostPlatform.isLinux;
  };
}
