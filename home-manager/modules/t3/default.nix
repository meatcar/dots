{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [ ../me.nix ];

  options.me.t3.worktreesDirectory = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = "${config.me.gitRoot}/.worktrees";
    defaultText = lib.literalExpression ''"''${config.me.gitRoot}/.worktrees"'';
    description = "Directory where T3 Code creates Git worktrees, patched into ~/.t3/userdata/settings.json when present.";
  };

  config = {
    home.packages = [
      pkgs.amp-acp
      pkgs.t3-sync-amp-acp
    ];

    # FIXME: Remove the local command override once a release after v0.13.0 includes our fixes.
    # https://github.com/tao12345666333/amp-acp/releases
    home.activation.t3SyncAmpAcp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run ${lib.getExe pkgs.t3-sync-amp-acp} --local --if-configured --command ${lib.escapeShellArg "${config.home.profileDirectory}/bin/amp-acp"}
    '';

    # NOTE: T3 has no env var, CLI flag, or ManagedPolicy key for worktreesDirectory;
    # ~/.t3/userdata/settings.json is the sole config surface and T3 watches it live.
    home.activation.t3WorktreesDirectory = lib.mkIf (config.me.t3.worktreesDirectory != null) (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe pkgs.python3} ${./patch-worktrees-dir.py} --dir ${lib.escapeShellArg config.me.t3.worktreesDirectory}
      ''
    );
  };
}
