# UPSTREAM(dank-material-shell): local bug fixes; submit upstream.
#
# Patches upstream display-profile, khal startup, app strip, memory, and media bugs:
# - matchedProfile is only computed at startup and behind auto-select, so
#   with auto-select off the `dms ipc` [matched] tag goes permanently stale
# - khal availability stays false after a transient startup failure
# - ApplicationStrip reads `name` of null toplevel screens and floods the log
# - dgop counts page cache as used when kernel GPUReclaim exceeds MemTotal
# - the Bluetooth MPRIS bridge relays headset commands to KDE Connect mirrors,
#   so a phone that starts playing is paused by its own earbuds via this machine
{
  pkgs,
  inputs,
  quickshell,
}:
let
  orig = inputs.dank-material-shell.packages.${pkgs.stdenv.hostPlatform.system}.dms-shell;
in
pkgs.runCommand "dms-shell-patched"
  {
    inherit (orig) meta;
    nativeBuildInputs = [
      pkgs.python3
      quickshell
    ];
  }
  ''
    cp -r ${orig} $out
    chmod -R u+w $out
    patch -p1 -d $out < ${./display-config-state.patch}
    patch -p1 -d $out < ${./calendar-khal-retry.patch}
    patch -p1 -d $out < ${./application-strip-null-screen.patch}
    patch -p1 -d $out < ${./dgop-gpu-reclaim.patch}
    patch -p1 -d $out < ${./bluetooth-mpris-skip-kdeconnect.patch}
    python3 ${./test-calendar-khal-retry.py} $out/share/quickshell/dms/Services/CalendarKhalBackend.qml
    # The bin/dms wrapper hardcodes the original store path for both the
    # .dms-wrapped binary and the -c QML directory.  Repoint them to $out
    # so quickshell loads the patched QML.
    substituteInPlace $out/bin/dms \
      --replace-fail '${orig}' "$out"
  ''
