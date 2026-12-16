{
  lib,
  rustPlatform,
  tmux,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  # Home Manager's plugin loader expects a tmuxplugin-* name and an rtp.
  pname = "tmuxplugin-aw-watcher-tmux";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./Cargo.lock
      ./Cargo.toml
      ./src
    ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  env.TMUX_BIN = lib.getExe tmux;
  passthru.rtp = "${finalAttrs.finalPackage}/bin/aw-watcher-tmux";

  meta = {
    description = "ActivityWatch watcher for tmux sessions";
    mainProgram = "aw-watcher-tmux";
    inherit (tmux.meta) platforms;
  };
})
