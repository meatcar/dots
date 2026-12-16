{
  lib,
  runCommandCC,
  systemd,
  zig,
}:
let
  inputs = {
    nativeBuildInputs = [ zig ];
    buildInputs = [ systemd ];
  };
  bindings = runCommandCC "unmetered-watch-api.zig" inputs ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    zig translate-c -lc -I${lib.getDev systemd}/include ${./api.h} > "$out"
  '';
in
runCommandCC "unmetered-watch"
  (
    inputs
    // {
      meta = {
        mainProgram = "unmetered-watch";
        platforms = lib.platforms.linux;
      };
    }
  )
  ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    cp ${bindings} api.zig
    cp ${./main.zig} main.zig
    zig fmt --check main.zig
    mkdir -p "$out/bin"
    zig build-exe -mcpu=baseline -O safe -fstrip -fsingle-threaded -fPIE \
      main.zig -lc -L${lib.getLib systemd}/lib -lsystemd -femit-bin="$out/bin/unmetered-watch"
  ''
