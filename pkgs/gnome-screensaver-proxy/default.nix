{
  lib,
  dbus,
  pkg-config,
  python3,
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
    buildInputs = [ systemd ];
  };
  bindings = runCommandCC "screensaver-api.zig" inputs ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    zig translate-c -lc $(pkg-config --cflags libsystemd) ${./api.h} > "$out"
  '';
  testPython = python3.withPackages (ps: [ ps.dbus-next ]);
in
runCommandCC "gnome-screensaver-proxy"
  (
    inputs
    // {
      meta = {
        mainProgram = "gnome-screensaver-proxy";
        platforms = lib.platforms.linux;
      };
    }
  )
  ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    cp ${bindings} api.zig
    cp ${./api.h} api.h
    cp ${./main.zig} main.zig
    cc -O2 -fPIE -I. -c ${./vtable.c} -o vtable.o
    zig fmt --check main.zig
    mkdir -p "$out/bin"
    zig build-exe -mcpu=baseline -lc -O safe -fstrip -fsingle-threaded -fPIE \
      main.zig vtable.o $(pkg-config --libs libsystemd) -femit-bin="$out/bin/gnome-screensaver-proxy"
    PATH=${lib.makeBinPath [ dbus ]}:$PATH ${testPython}/bin/python ${./test.py} "$out/bin/gnome-screensaver-proxy"
  ''
