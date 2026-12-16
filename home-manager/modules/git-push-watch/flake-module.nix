{
  perSystem =
    { pkgs, lib, ... }:
    let
      testPython = pkgs.python3.withPackages (ps: [ ps.dbus-next ]);
    in
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        git-push-watch =
          pkgs.runCommand "git-push-watch-check"
            {
              nativeBuildInputs = [
                pkgs.dbus
                pkgs.git
                testPython
              ];
              PYTHONDONTWRITEBYTECODE = "1";
            }
            ''
              ${lib.getExe pkgs.git-push-watch} --help >/dev/null 2>&1
              dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf -- \
                python3 -B ${./test_watch.py} ${lib.getExe pkgs.git-push-watch}
              touch "$out"
            '';
      };
    };
}
