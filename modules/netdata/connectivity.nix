{
  runCommandCC,
  zig,
  pkg-config,
  libnl,
  liboping,
  systemd,
  writeShellApplication,
  miniupnpc,
  python3,
}:
let
  diagnose = writeShellApplication {
    name = "connectivity-diagnose";
    runtimeInputs = [
      systemd
      miniupnpc
    ];
    text = ''exec ${python3}/bin/python3 -I ${./diagnose.py} "$@"'';
  };
  inputs = {
    nativeBuildInputs = [
      zig
      pkg-config
    ];
    buildInputs = [
      libnl
      liboping
      systemd
    ];
  };
  # Cache header translation separately from edits to the collector.
  bindings = runCommandCC "netdata-connectivity-api.zig" inputs ''
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
    includes=$(pkg-config --cflags libnl-route-3.0 liboping libsystemd)
    zig translate-c -lc $includes ${./connectivity.h} > "$out"
  '';
in
runCommandCC "netdata-connectivity" inputs ''
  export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
  cp ${bindings} api.zig
  substitute ${./connectivity.zig} connectivity.zig \
    --replace-fail '@diagnose@' '${diagnose}/bin/connectivity-diagnose'
  libs=$(pkg-config --libs libnl-route-3.0 liboping libsystemd)
  zig fmt --check connectivity.zig
  zig test -mcpu=baseline -lc connectivity.zig $libs
  mkdir -p "$out/bin"
  zig build-exe -mcpu=baseline -lc -O safe -fstrip -fsingle-threaded -fPIE \
    connectivity.zig $libs -femit-bin="$out/bin/connectivity.plugin"
''
