{ inputs, lib, ... }:
let
  names = builtins.attrNames (
    lib.filterAttrs (
      name: type: type == "directory" && builtins.pathExists ../pkgs/${name}/default.nix
    ) (builtins.readDir ../pkgs)
  );

  overlay = final: _prev: lib.genAttrs names (name: final.callPackage ../pkgs/${name} { });

  packageModule = name: {
    perSystem =
      { pkgs, ... }:
      let
        pkg = pkgs.${name};
        check = ../pkgs/${name}/checks.nix;
      in
      {
        packages = lib.optionalAttrs (lib.meta.availableOn pkgs.stdenv.hostPlatform pkg) { ${name} = pkg; };
        checks = lib.optionalAttrs (builtins.pathExists check) { ${name} = pkgs.callPackage check { }; };
      };
  };

  nixpkgsConfig = {
    config.allowUnfree = true;
    overlays = [ overlay ];
  };

  pkgsFor =
    linux: darwin: system:
    import (if lib.hasSuffix "-darwin" system then darwin else linux) (
      { inherit system; } // nixpkgsConfig
    );
  stableFor = pkgsFor inputs.nixpkgs inputs.nixpkgs-darwin;
  unstableFor = pkgsFor inputs.nixpkgs-unstable inputs.nixpkgs-unstable-darwin;
in
{
  imports = map packageModule names;
  _module.args = { inherit nixpkgsConfig unstableFor; };
  flake.overlays.default = overlay;

  perSystem =
    { pkgs, system, ... }:
    {
      _module.args.pkgs = stableFor system;
      legacyPackages = pkgs;
    };
}
