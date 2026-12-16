{
  runCommand,
  python3,
  tmux,
  aw-watcher-tmux,
}:
runCommand "aw-watcher-tmux-check"
  {
    # The fixture binds an ephemeral loopback port for its fake ActivityWatch API.
    __darwinAllowLocalNetworking = true;
    nativeBuildInputs = [
      python3
      tmux
    ];
  }
  ''
    python3 ${./test_watcher.py} ${aw-watcher-tmux.rtp}
    touch "$out"
  ''
