{ lib, rustPlatform }:
rustPlatform.buildRustPackage {
  pname = "niri-workspaces";
  version = "0.1.0";
  src = ./.;
  cargoLock.lockFile = ./Cargo.lock;

  meta = {
    mainProgram = "niri-workspaces";
    platforms = lib.platforms.linux;
  };
}
