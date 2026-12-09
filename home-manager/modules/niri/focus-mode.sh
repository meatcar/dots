#!/bin/sh
# Focus mode: dim every window but a pinned one, even after focus moves.
# Off: turn on, pinning the focused window. On: pin the focused window instead,
# or turn off when it is already pinned (or nothing is focused).
#
# The dim rule ($FOCUS_MODE_RULES) is an optional include this adds or removes;
# the pinned window opts out with toggle-window-rule-opacity, which niri clears
# by itself once the rule is gone. niri doesn't report that opt-out, so the pin
# is kept in $state next to $NIRI_SOCKET, which changes when niri restarts and
# its window IDs start over.
# `niri` comes from PATH on purpose so its IPC matches the running compositor.
include="${XDG_CONFIG_HOME:-$HOME/.config}/niri/focus-mode.kdl"
state="${XDG_RUNTIME_DIR:?}/niri-focus-mode"

# load-config-file only queues the reload, and niri ignores the opacity toggle
# on a window the dim rule doesn't cover yet, so wait for the ConfigLoaded event
# niri sends once it has applied the config. The event stream starts with one
# for the current config; the next one is this reload.
load_config() {
  fifo="$state.$$"
  mkfifo "$fifo"
  niri msg -j event-stream >"$fifo" &
  stream=$!
  seen=0
  while read -r event; do
    case $event in
    '{"ConfigLoaded"'*)
      seen=$((seen + 1))
      if [ "$seen" -eq 2 ]; then break; fi
      niri msg action load-config-file
      ;;
    esac
  done <"$fifo"
  kill "$stream" 2>/dev/null || true
  rm -f "$fifo"
}

focused=$(niri msg -j focused-window | jq -r '.id // empty')
pinned=
if [ -r "$state" ]; then
  read -r socket id <"$state" || true
  if [ "$socket" = "$NIRI_SOCKET" ]; then pinned=$id; fi
fi

if [ ! -L "$include" ]; then
  ln -s "$FOCUS_MODE_RULES" "$include"
  load_config
elif [ -z "$focused" ] || [ "$focused" = "$pinned" ]; then
  rm -f "$include" "$state"
  niri msg action load-config-file
  exit
elif [ -n "$pinned" ]; then
  niri msg action toggle-window-rule-opacity --id "$pinned"
fi
if [ -n "$focused" ]; then
  niri msg action toggle-window-rule-opacity --id "$focused"
  printf '%s %s\n' "$NIRI_SOCKET" "$focused" >"$state"
fi
