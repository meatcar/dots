{
  perSystem = { pkgs, ... }: {
    checks.audio-record = pkgs.callPackage ./tests.nix { };
  };
}
