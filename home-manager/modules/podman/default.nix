{
  pkgs,
  lib,
  ...
}:
let
  podman = lib.getExe pkgs.podman;
  # Wrapper that puts containers on the podman bridge network so Traefik can
  # reach them.  Only affects run/create; other subcommands pass through.
  podman-bridged = pkgs.writeShellScriptBin "podman-bridged" ''
    set -euo pipefail
    export PODMAN_COMPOSE_PROVIDER=${lib.getExe pkgs.podman-compose}
    exec ${podman} "$@"
  '';

  podman-compose = pkgs.writeShellScriptBin "podman-compose" ''
    set -euo pipefail
    export PODMAN_COMPOSE_PROVIDER=${lib.getExe pkgs.podman-compose}

    exec "${podman}" compose "$@"
  '';

  devcontainer-podman = pkgs.writeShellScriptBin "devcontainer" ''
    set -euo pipefail
    args=()
    injected=false
    for arg in "$@"; do
      args+=("$arg")
      if [ "$injected" = false ] && { [ "$arg" = "up" ] || [ "$arg" = "build" ] || [ "$arg" = "exec" ] || [ "$arg" = "run-user-commands" ] || [ "$arg" = "set-up" ]; }; then
        args+=("--docker-path" "${lib.getExe podman-bridged}")
        if [ "$arg" = "up" ] || [ "$arg" = "build" ]; then
          args+=("--docker-compose-path" "${lib.getExe podman-compose}")
        fi
        injected=true
      fi
    done
    exec ${lib.getExe pkgs.devcontainer} "''${args[@]}"
  '';
in
{
  imports = [ ../traefik ];

  config = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    services.traefik = {
      enable = true;
      staticConfigOptions = {
        entryPoints.web.address = ":80";
        api = {
          dashboard = true;
          insecure = true;
        };
        providers.docker = {
          exposedByDefault = false;
          defaultRule = "Host(`{{ .ContainerName }}.localhost`)";
        };
      };
      dynamicConfigOptions = {
        http.routers.dashboard = {
          rule = "Host(`traefik.localhost`)";
          service = "api@internal";
        };
      };
    };

    home.packages = with pkgs; [
      lazydocker
      podman-tui
      devcontainer-podman
      podman-compose
    ];

    # not using home-manager
    # services.podman.enable = true;
    xdg.configFile."containers/policy.json".source = "${pkgs.skopeo.src}/default-policy.json";

    programs.fish.completions = {
      podman.body = ''
        ${pkgs.podman}/bin/podman completion fish | source
      '';
    };
  };
}
