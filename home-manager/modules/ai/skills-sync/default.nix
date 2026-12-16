{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.me.ai.skillsSync;
  syncBin = pkgs.writeShellApplication {
    name = "ai-skills-sync";
    runtimeInputs = [
      pkgs.python3
      pkgs.bun
      pkgs.git
      pkgs.coreutils
    ];
    text = ''
      exec python3 ${./sync.py} \
        --repo-url ${lib.escapeShellArg cfg.repoUrl} \
        --branch ${lib.escapeShellArg cfg.branch} \
        --cache-dir ${lib.escapeShellArg cfg.cacheDir} \
        --lock-file ${lib.escapeShellArg cfg.lockFile} \
        ${if cfg.mirrorClaude then "--mirror-claude" else "--no-mirror-claude"} \
        "$@"
    '';
  };
in
{
  options.me.ai.skillsSync = {
    repoUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://github.com/meatcar/ai-skills.git";
      description = "Git remote URL cloned into the isolated sync cache directory.";
    };

    branch = lib.mkOption {
      type = lib.types.str;
      default = "main";
      description = "Git branch to fetch and sync from repoUrl.";
    };

    cacheDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.cacheHome}/ai-skills";
      defaultText = lib.literalExpression ''"''${config.xdg.cacheHome}/ai-skills"'';
      description = "Isolated cache clone directory used for running ai-skills sync.";
    };

    lockFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.cacheHome}/ai-skills.lock";
      defaultText = lib.literalExpression ''"''${config.xdg.cacheHome}/ai-skills.lock"'';
      description = "Lock file preventing concurrent ai-skills-sync runs.";
    };

    mirrorClaude = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Mirror managed Codex skills into ~/.claude/skills when ai-skills has no native claude harness yet.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = syncBin;
      defaultText = lib.literalExpression "ai-skills-sync";
      description = "Configured ai-skills-sync executable.";
    };
  };

  config = {
    home.packages = [ syncBin ];
  };
}
