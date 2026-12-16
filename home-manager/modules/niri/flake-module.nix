{
  perSystem = { pkgs, lib, ... }: {
    checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      # buildRustPackage runs the fixture tests as part of the build.
      inherit (pkgs) niri-workspaces;
    };
  };
}
