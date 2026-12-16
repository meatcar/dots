{
  perSystem = { pkgs, lib, ... }: {
    checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      worktree-dedup = pkgs.runCommand "worktree-dedup-check" { } ''
        ${pkgs.python3}/bin/python3 -B -m unittest discover -s ${./.}
        touch "$out"
      '';
    };
  };
}
