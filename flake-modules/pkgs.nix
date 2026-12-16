{ inputs, lib, ... }:
let
  # Each package owns its default.nix and, optionally, a sibling tests.nix.
  packageFiles =
    lib.concatMapAttrs (
      name: type:
      let
        file = ../pkgs + "/${name}/default.nix";
      in
      lib.optionalAttrs (type == "directory" && builtins.pathExists file) { ${name} = file; }
    ) (builtins.readDir ../pkgs)
    // {
      t3-sync-amp-acp = ../home-manager/modules/t3/package.nix;
    };

  overlay = final: _prev: lib.mapAttrs (_: file: final.callPackage file { }) packageFiles;

  nixpkgsConfig = {
    config.allowUnfree = true;
    overlays = [ overlay ];
  };

  pkgsFor = source: system: import source ({ inherit system; } // nixpkgsConfig);
  unstableFor =
    system:
    pkgsFor (
      if lib.hasSuffix "-darwin" system then inputs.nixpkgs-unstable-darwin else inputs.nixpkgs-unstable
    ) system;
in
{
  _module.args = { inherit nixpkgsConfig unstableFor; };
  flake.overlays.default = overlay;

  perSystem =
    { pkgs, system, ... }:
    let
      tests = lib.mapAttrs (_: file: builtins.dirOf file + "/tests.nix") packageFiles;
    in
    {
      _module.args.pkgs = pkgsFor (
        if lib.hasSuffix "-darwin" system then inputs.nixpkgs-darwin else inputs.nixpkgs
      ) system;

      packages = lib.filterAttrs (_: pkg: lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) (
        builtins.intersectAttrs packageFiles pkgs
      );
      checks = lib.mapAttrs (_: file: pkgs.callPackage file { }) (
        lib.filterAttrs (_: file: builtins.pathExists file) tests
      );

      # Keep the complete package set searchable via `nix search .`.
      legacyPackages = pkgs;
    };
}
