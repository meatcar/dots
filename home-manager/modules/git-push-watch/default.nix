{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.me.gitPushWatch;
  activeRules = lib.filterAttrs (_: rule: rule.enable) cfg.rules;
  configJson = pkgs.writeText "git-push-watch.json" (
    builtins.toJSON {
      inherit (cfg) url tokenFile stateFile;
      pingSec = cfg.pingInterval;
      pongTimeoutSec = cfg.pongTimeout;
      maxBackoffSec = cfg.maxBackoff;
      rules = lib.mapAttrsToList (name: rule: {
        inherit name;
        inherit (rule)
          repo
          ref
          repoDir
          workingDirectory
          command
          ;
        env = rule.environment;
      }) activeRules;
    }
  );
  extraPath = lib.concatMap (rule: rule.path) (lib.attrValues activeRules);
in
{
  options.me.gitPushWatch = {
    enable = lib.mkEnableOption "multiplexed WebSocket git-push-watch user service";

    url = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "wss://hooks.example.com/events/git";
      description = "WebSocket URL emitting git push notifications.";
    };

    tokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/user/1000/agenix/gitPushSubscriberToken";
      description = "Optional path to a file containing the Bearer authentication token.";
    };

    stateFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.stateHome}/git-push-watch/state.json";
      defaultText = lib.literalExpression ''"''${config.xdg.stateHome}/git-push-watch/state.json"'';
      description = "Path to the state file recording Last-Event-ID and per-rule synced SHAs.";
    };

    pingInterval = lib.mkOption {
      type = lib.types.ints.positive;
      default = 45;
      description = "Seconds between RFC 6455 WebSocket keepalive Ping frames while idle.";
    };

    pongTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 15;
      description = "Seconds to wait for a Pong reply before treating the connection as stale.";
    };

    maxBackoff = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = "Maximum reconnect backoff in seconds while online.";
    };

    rules = lib.mkOption {
      default = { };
      description = "Allowlist of approved local commands triggered by matching (repo, ref) push events.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether this rule is active.";
            };

            repo = lib.mkOption {
              type = lib.types.str;
              example = "meatcar/ai-skills";
              description = "Repository identifier (owner/name) matched against incoming push events.";
            };

            ref = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = "refs/heads/main";
              description = "Git ref matched against incoming push events (null matches any ref).";
            };

            repoDir = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "/git/hub/meatcar/ai-skills";
              description = "Optional local developer checkout; pushes whose SHA already matches HEAD are skipped without mutating it.";
            };

            workingDirectory = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional working directory for the approved command.";
            };

            command = lib.mkOption {
              type = lib.types.nonEmptyListOf lib.types.str;
              description = "Explicit argv executed directly (no shell) when a matching remote push arrives.";
            };

            environment = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              description = "Extra environment variables passed to the approved command.";
            };

            path = lib.mkOption {
              type = lib.types.listOf lib.types.package;
              default = [ ];
              description = "Extra packages added to the service PATH for this rule.";
            };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.url != null && cfg.url != "";
        message = "me.gitPushWatch.url must be set when me.gitPushWatch.enable is true.";
      }
      {
        assertion = lib.all (name: builtins.match "[a-zA-Z0-9][a-zA-Z0-9._-]*" name != null) (
          builtins.attrNames cfg.rules
        );
        message = "me.gitPushWatch rule names must start with a letter or digit and contain only letters, digits, '.', '_' or '-'.";
      }
    ];

    systemd.user.services.git-push-watch = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      Unit = {
        Description = "Multiplexed WebSocket git push watcher";
        StartLimitIntervalSec = 0;
        After = lib.optionals (cfg.tokenFile != null) [ "agenix.service" ];
        Wants = lib.optionals (cfg.tokenFile != null) [ "agenix.service" ];
      };
      Service = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe pkgs.git-push-watch)
          "--config"
          "${configJson}"
        ];
        Environment = [
          "PATH=${
            lib.makeBinPath (
              [
                pkgs.git
                pkgs.coreutils
              ]
              ++ extraPath
            )
          }"
        ];
        Restart = "always";
        RestartSec = 5;
        TimeoutStopSec = 15;
        NoNewPrivileges = true;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
