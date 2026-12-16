#!/usr/bin/env bash
# Run against a private server with no hardware modules and a fake brightness fd.
set -euo pipefail

d=$(mktemp -d)
cleanup() {
  if [[ -n ${monitor:-} ]]; then kill "$monitor" 2>/dev/null || true; fi
  if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || true; fi
  wait
  rm -rf "$d"
}
trap cleanup EXIT
export HOME=$d XDG_RUNTIME_DIR=$d XDG_CONFIG_HOME=$d/config
export PULSE_RUNTIME_PATH=$d/pulse PULSE_STATE_PATH=$d/state PULSE_SERVER=unix:$d/native
unset DBUS_SESSION_BUS_ADDRESS DISPLAY
pulseaudio -n --daemonize=no --exit-idle-time=-1 --use-pid-file=no --disable-shm \
  --realtime=no --high-priority=no \
  --load="module-native-protocol-unix socket=$d/native" \
  --load="module-null-source source_name=first" \
  --load="module-null-source source_name=second" >"$d/server.log" 2>&1 &
server=$!

control() {
  pactl --server="$PULSE_SERVER" "$@"
}

for _ in {1..200}; do
  if [[ -S $d/native ]] && control info >/dev/null; then break; fi
  kill -0 "$server" 2>/dev/null || break
  sleep 0.02
done
control info >/dev/null || {
  cat "$d/server.log" >&2
  exit 1
}

expect_led() {
  for _ in {1..200}; do
    kill -0 "$monitor"
    if [[ $(<"$d/led") == "$1" ]]; then return; fi
    sleep 0.02
  done
  echo "Expected LED $1, got $(<"$d/led")" >&2
  exit 1
}

control set-default-source first
control set-source-mute first 1
: >"$d/led"
"$1" 3<>"$d/led" &
monitor=$!
expect_led 1
control set-source-mute first 0
expect_led 0
control set-source-mute second 1
sleep 0.1
expect_led 0
control set-default-source second
expect_led 1
control set-default-source first
expect_led 0

# A server disconnect must reach systemd as a failure so it can reconnect.
kill "$server"
wait "$server"
unset server
for _ in {1..200}; do
  if ! kill -0 "$monitor" 2>/dev/null; then break; fi
  sleep 0.02
done
if kill -0 "$monitor" 2>/dev/null; then
  echo "Monitor stayed alive after the server exited" >&2
  exit 1
fi
status=0
wait "$monitor" || status=$?
unset monitor
[[ $status == 1 ]]
