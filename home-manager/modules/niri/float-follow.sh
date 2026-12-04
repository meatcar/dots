#!/bin/sh
# Make floating windows sticky: whenever a workspace becomes active, pull the
# floating windows from that output's other workspaces onto it.
# UPSTREAM(niri#932): drop once niri has native pinned windows.
#
# `niri` comes from PATH on purpose so its IPC matches the running compositor.
# A numeric reference is a workspace index on the window's own output, which
# is the target's output here.
niri msg -j event-stream |
  jq --unbuffered -r '.WorkspaceActivated.id // empty' |
  while read -r ws; do
    niri msg -j windows |
      jq -r --argjson ws "$ws" --argjson workspaces "$(niri msg -j workspaces)" '
        ($workspaces | map({key: (.id | tostring), value: .output}) | from_entries) as $output
        | ($workspaces[] | select(.id == $ws)) as $target
        | .[]
        | select(.is_floating and .workspace_id != $ws
            and $output[.workspace_id | tostring] == $target.output)
        | "\(.id) \($target.idx)"' |
      while read -r win idx; do
        niri msg action move-window-to-workspace --window-id "$win" --focus false "$idx" ||
          echo "float-follow: could not move window $win to workspace index $idx" >&2
      done
  done
echo "float-follow: niri event stream ended" >&2
exit 1
