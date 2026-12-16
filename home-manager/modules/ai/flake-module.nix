{
  perSystem = { pkgs, ... }: {
    checks.ai-commit-trailers = pkgs.callPackage ./commit-trailers/tests.nix { };
    checks.amp-accounts = pkgs.callPackage ./amp/tests.nix { };
  };
}
