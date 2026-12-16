{
  lib,
  libpulseaudio,
  pulseaudio,
  runCommandCC,
  zig,
}:
let
  inputs = {
    nativeBuildInputs = [ zig ];
    buildInputs = [ libpulseaudio ];
  };

  # Cache header translation separately from edits to the monitor.
  bindings = runCommandCC "t14-micmuteled-api.zig" inputs ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    zig translate-c -lc -I${lib.getDev libpulseaudio}/include ${./api.h} > "$out"
  '';
in
runCommandCC "t14-micmuteled"
  (
    inputs
    // {
      meta = {
        mainProgram = "t14-micmuteled";
        platforms = lib.platforms.linux;
      };
    }
  )
  ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    cp ${bindings} api.zig
    cp ${./main.zig} main.zig
    libs="-lc -L${lib.getLib libpulseaudio}/lib -lpulse"
    zig fmt --check main.zig
    zig test -mcpu=baseline main.zig $libs
    mkdir -p "$out/bin"
    zig build-exe -mcpu=baseline -O safe -fstrip -fsingle-threaded -fPIE \
      main.zig $libs -femit-bin="$out/bin/t14-micmuteled"
    PATH=${lib.makeBinPath [ pulseaudio ]}:$PATH bash ${./test-pulse.sh} "$out/bin/t14-micmuteled"
  ''
