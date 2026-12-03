_: {
  perSystem =
    { pkgs, ... }:
    {
      checks = {
        bun-brotli = pkgs.runCommand "bun-brotli" { } ''
          ${pkgs.bun}/bin/bun ${../scripts/tests/brotli-invalid-input.cjs}
          touch $out
        '';
        nodejs-brotli = pkgs.runCommand "nodejs-brotli" { } ''
          ${pkgs.nodejs}/bin/node ${../scripts/tests/brotli-invalid-input.cjs}
          touch $out
        '';
      };
    };
}
