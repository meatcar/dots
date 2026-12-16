{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.me.ai.commitTrailers;
  trailers = pkgs.callPackage ./package.nix { };
in
{
  options.me.ai.commitTrailers.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Automatically add AI agent attribution trailers to git and jj commits.";
  };

  config = lib.mkIf cfg.enable {
    programs.git.settings.hook.agent-trailers = lib.mkIf config.programs.git.enable {
      event = "prepare-commit-msg";
      command = lib.getExe trailers.gitHook;
    };

    programs.jujutsu = lib.mkIf config.programs.jujutsu.enable {
      package = trailers.wrapJujutsu pkgs.jujutsu;
      settings.templates.commit_trailers = trailers.commitTrailersTemplate;
    };
  };
}
