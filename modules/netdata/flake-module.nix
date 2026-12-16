{
  perSystem = { pkgs, lib, ... }: {
    checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      netdata-connectivity = pkgs.callPackage ./connectivity.nix { };
    };
  };
}
