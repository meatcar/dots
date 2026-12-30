{
  perSystem =
    { pkgs, ... }:
    {
      checks.t3-worktrees-dir = pkgs.runCommand "t3-worktrees-dir-check" { } ''
        ${pkgs.python3}/bin/python3 -B -m unittest discover -s ${./.}
        touch "$out"
      '';
    };
}
