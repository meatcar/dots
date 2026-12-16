{ lib, ... }:
{
  imports = builtins.filter (path: baseNameOf path == "flake-module.nix") (
    lib.concatMap lib.filesystem.listFilesRecursive [
      ../home-manager/modules
      ../modules
      ../scripts/tests
    ]
  );
}
