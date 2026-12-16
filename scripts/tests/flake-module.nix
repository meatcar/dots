{
  perSystem =
    { pkgs, lib, ... }:
    let
      brotli =
        name: runtime:
        pkgs.runCommand name { } ''
          ${runtime} ${./brotli-invalid-input.cjs}
          touch "$out"
        '';
    in
    {
      checks = {
        bun-brotli = brotli "bun-brotli" "${pkgs.bun}/bin/bun";
        nodejs-brotli = brotli "nodejs-brotli" "${pkgs.nodejs}/bin/node";
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        watson-hooks = pkgs.runCommand "watson-hooks" { } ''
          sh ${./watson-hooks.sh} \
            ${../../modules/impermanence/check-live-mounts.sh} \
            ${../../modules/laptop/sleep/hibernate-prep.sh}
          touch "$out"
        '';
      };
    };
}
