{
  lib,
  curlFull,
  pkg-config,
  runCommandCC,
  systemd,
  zig,
}:
let
  inputs = {
    nativeBuildInputs = [
      zig
      pkg-config
    ];
    buildInputs = [
      curlFull
      systemd
    ];
  };
  bindings = runCommandCC "git-push-watch-api.zig" inputs ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    zig translate-c -lc $(pkg-config --cflags libsystemd libcurl) ${./api.h} > "$out"
  '';
in
runCommandCC "git-push-watch"
  (
    inputs
    // {
      meta = {
        description = "Multiplexed WebSocket git push watcher with NetworkManager and logind awareness";
        mainProgram = "git-push-watch";
        platforms = lib.platforms.linux;
      };
    }
  )
  ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    cp ${bindings} api.zig
    cp ${./api.h} api.h
    cp ${./event.zig} event.zig
    cp ${./main.zig} main.zig
    cc -O2 -Wall -Wextra -fPIE -I. $(pkg-config --cflags libsystemd libcurl) -c ${./shim.c} -o shim.o
    zig fmt --check main.zig event.zig
    zig test event.zig
    mkdir -p "$out/bin"
    zig build-exe -mcpu=baseline -lc -O safe -fstrip -fsingle-threaded -fPIE \
      main.zig shim.o $(pkg-config --libs libsystemd libcurl) -femit-bin="$out/bin/git-push-watch"
  ''
