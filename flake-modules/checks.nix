_: {
  perSystem =
    { pkgs, ... }:
    {
      checks = {
        ai-commit-trailers = pkgs.callPackage ../home-manager/modules/ai/commit-trailers/tests.nix { };
        amp-accounts = pkgs.callPackage ../home-manager/modules/ai/amp/tests.nix { };
        audio-record = pkgs.callPackage ../home-manager/modules/audio-record/tests.nix { };

        bun-brotli = pkgs.runCommand "bun-brotli" { } ''
          ${pkgs.bun}/bin/bun ${../scripts/tests/brotli-invalid-input.cjs}
          touch $out
        '';
        nodejs-brotli = pkgs.runCommand "nodejs-brotli" { } ''
          ${pkgs.nodejs}/bin/node ${../scripts/tests/brotli-invalid-input.cjs}
          touch $out
        '';
      }
      // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        netdata-connectivity = pkgs.callPackage ../modules/netdata/connectivity.nix { };
        watson-hooks = pkgs.runCommand "watson-hooks" { } ''
          sh ${../scripts/tests/watson-hooks.sh} \
            ${../modules/impermanence/check-live-mounts.sh} \
            ${../modules/laptop/sleep/hibernate-prep.sh}
          touch "$out"
        '';
        worktree-dedup = pkgs.runCommand "worktree-dedup-check" { } ''
          ${pkgs.python3}/bin/python3 -B -m unittest discover -s ${../home-manager/modules/worktree-dedup}
          touch "$out"
        '';
      };
    };
}
