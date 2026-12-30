{
  config,
  lib,
  pkgs,
  llm-agents,
  osConfig,
  ...
}:
let
  profiles = config.me.amp.profiles;
  accounts = lib.mapAttrs (
    name: _:
    pkgs.writeShellApplication {
      name = "amp-account-${name}";
      runtimeInputs = [
        pkgs.bubblewrap
        pkgs.coreutils
      ];
      text =
        builtins.replaceStrings
          [ "@amp@" "@account@" "@python@" "@bwrap-helper@" ]
          [
            "${llm-agents.amp}/bin/amp"
            (lib.escapeShellArg name)
            "${pkgs.python3}/bin/python3"
            "${./amp-bwrap.py}"
          ]
          (builtins.readFile ./amp-account.sh);
    }
  ) profiles;
  wrappers = lib.mapAttrs (
    name: profile:
    let
      runner = lib.optionalString (profile.runner.directory != null) profile.runner.id;
    in
    pkgs.writeShellApplication {
      name = "amp-${profile.alias}";
      text = ''exec ${pkgs.python3}/bin/python3 ${./amp-launch.py} ${lib.getExe accounts.${name}} ${lib.escapeShellArg runner} "$PWD" "$@"'';
    }
  ) profiles;
in
{
  imports = [ ./desktop.nix ];

  options.me.amp.profiles = lib.mkOption {
    default = { };
    description = "Isolated Amp profiles and optional background runners.";
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            alias = lib.mkOption {
              type = lib.types.strMatching "[a-zA-Z0-9][a-zA-Z0-9-]*";
              default = name;
              description = "Command suffix for amp-<alias>.";
            };
            namespaces = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "@[^/]+");
              default = [ ];
              example = [ "@acme" ];
              description = "Amp namespaces whose Git repositories authenticate with this profile.";
            };
            runner = {
              directory = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Working directory to serve; null disables the runner.";
              };
              id = lib.mkOption {
                type = lib.types.strMatching "[a-zA-Z0-9][a-zA-Z0-9-]*";
                readOnly = true;
                default = "${osConfig.networking.hostName}";
                description = "Runner ID derived from the hostname.";
              };
              exclude = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "Directory discovery exclusions.";
              };
            };
          };
          # NOTE: skip centralized and in-repo worktree directories across all runners.
          config.runner.exclude = [
            ".worktrees"
            "**/.claude/worktrees"
            "**/.agents/worktrees"
          ];
        }
      )
    );
  };

  config = {
    assertions = [
      {
        assertion = lib.all (name: builtins.match "[a-zA-Z0-9][a-zA-Z0-9-]*" name != null) (
          builtins.attrNames profiles
        );
        message = "Amp profile names must contain only letters, digits and hyphens, starting with a letter or digit.";
      }
      {
        assertion =
          let
            aliases = map (profile: profile.alias) (builtins.attrValues profiles);
          in
          builtins.length aliases == builtins.length (lib.unique aliases);
        message = "Amp profile aliases must be unique.";
      }
    ];

    home.shellAliases = {
      amp = "amp-p";
    };

    # NOTE: lets git and Nix fetch private repos hosted on Amp.
    programs.git.settings.credential = {
      "https://ampcode.com/".helper = "!amp git-credential-helper";
    }
    // lib.concatMapAttrs (
      name: profile:
      lib.genAttrs' profile.namespaces (
        namespace:
        # NOTE: git matches credential URLs against the percent-encoded path.
        lib.nameValuePair "https://ampcode.com/${lib.replaceStrings [ "@" ] [ "%40" ] namespace}/" {
          # NOTE: "" drops the generic helper, which uses the caller's account.
          helper = [
            ""
            "${lib.getExe accounts.${name}} git-credential-helper"
          ];
        }
      )
    ) profiles;

    xdg.configFile."amp/AGENTS.md".source = config.me.llms.agents;

    home.packages = builtins.attrValues wrappers;
    systemd.user.services = lib.mapAttrs' (
      name: profile:
      let
        # NOTE: skip any directory owned by another profile's runner beneath this one.
        runnerRoot = lib.removeSuffix "/" profile.runner.directory;
        nestedRunnerDirs = lib.pipe profiles [
          (lib.filterAttrs (
            otherName: other:
            otherName != name
            && other.runner.directory != null
            && lib.hasPrefix "${runnerRoot}/" other.runner.directory
          ))
          builtins.attrValues
          (map (other: other.runner.directory))
        ];
        excludes = lib.unique (profile.runner.exclude ++ nestedRunnerDirs);
      in
      lib.nameValuePair "amp-runner-${name}" {
        Unit = {
          Description = "Amp ${name} runner";
          StartLimitIntervalSec = 0;
        };
        Service = {
          Type = "exec";
          WorkingDirectory = profile.runner.directory;
          # NOTE: user units cannot order after the system network-online.target.
          ExecStartPre = lib.mkIf osConfig.networking.networkmanager.enable "${pkgs.networkmanager}/bin/nm-online -q -t 60";
          # NOTE: amp exits on SIGTERM, but some child processes outlive it.
          TimeoutStopSec = 10;
          ExecStart = lib.escapeShellArgs (
            [
              (lib.getExe (
                pkgs.writeShellApplication {
                  name = "amp-runner-${name}";
                  # NOTE: --desktop runs its virtual desktop with these from PATH.
                  runtimeInputs = [
                    pkgs.labwc
                    pkgs.wlr-randr
                    pkgs.ffmpeg
                    pkgs.pulseaudio
                  ];
                  # NOTE: the runner downloads Waymote, which runs through nix-ld.
                  text = ''
                    export NIX_LD_LIBRARY_PATH=${
                      lib.makeLibraryPath [
                        pkgs.wayland
                        pkgs.libxkbcommon
                      ]
                    }''${NIX_LD_LIBRARY_PATH:+:$NIX_LD_LIBRARY_PATH}
                    exec ${lib.getExe accounts.${name}} "$@"
                  '';
                }
              ))
              "--no-tui"
              "--runner-id"
              profile.runner.id
              "--discover-dirs=${profile.runner.directory}"
              "--discover-depth"
              "5"
              "--remote-control-terminal"
              "--amp-env"
              "--desktop"
              "--share-network"
            ]
            ++ lib.concatMap (pattern: [
              "--discover-exclude"
              pattern
            ]) excludes
          );
          Environment = [ "AMP_SKIP_UPDATE_CHECK=1" ];
          Restart = "always";
          RestartSec = 15;
        };
        Install.WantedBy = [ "default.target" ];
      }
    ) (lib.filterAttrs (_: profile: profile.runner.directory != null) profiles);
  };
}
