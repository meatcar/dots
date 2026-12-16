{
  config,
  lib,
  pkgs,
  ...
}:
{
  home.packages = [
    pkgs.amp-acp
    pkgs.t3-sync-amp-acp
  ];

  # FIXME: Remove the local command override once a release after v0.13.0 includes our fixes.
  # https://github.com/tao12345666333/amp-acp/releases
  home.activation.t3SyncAmpAcp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${lib.getExe pkgs.t3-sync-amp-acp} --local --if-configured --command ${lib.escapeShellArg "${config.home.profileDirectory}/bin/amp-acp"}
  '';
}
