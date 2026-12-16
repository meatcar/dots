{
  perSystem =
    { pkgs, ... }:
    {
      checks = {
        ai-commit-trailers = pkgs.callPackage ./commit-trailers/tests.nix { };
        ai-skills-sync = pkgs.callPackage ./skills-sync/tests.nix { };
        amp-accounts = pkgs.callPackage ./amp/tests.nix { };
      };
    };
}
