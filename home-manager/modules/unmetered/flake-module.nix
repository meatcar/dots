{
  perSystem =
    { pkgs, lib, ... }:
    let
      python = pkgs.python3.withPackages (ps: [ ps.dbus-next ]);
      helper = pkgs.writeShellScript "test-unmetered-apply" (
        builtins.readFile ./mock.sh + builtins.readFile ./apply.sh
      );
    in
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        unmetered-watch =
          pkgs.runCommand "test-unmetered-watch"
            {
              nativeBuildInputs = [
                pkgs.dbus
                python
              ];
            }
            ''
              dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf -- \
                python3 ${./test_watch.py} ${lib.getExe pkgs.unmetered-watch} ${helper}
              touch "$out"
            '';
      };
    };
}
