#!/usr/bin/env bash
set -euo pipefail

# drive unmetered.target off nm's metered state. metered stops the target
# (and its PartOf= units, remembered as markers); unmetered restores both.
# opt in on metered by starting a unit manually; that clears its marker.
markers=$XDG_RUNTIME_DIR/unmetered.suspended
mkdir -p "$markers"

suspend() {
  local units=() stopped=() unit members
  members=$(systemctl --user show -p ConsistsOf --value unmetered.target)
  read -r -a units <<<"$members"
  for unit in "${units[@]}"; do
    if systemctl --user --quiet is-active "$unit"; then
      touch "$markers/$unit"
      stopped+=("$unit")
    fi
  done
  systemctl --user stop unmetered.target
  if [ "${#stopped[@]}" -gt 0 ]; then
    notify-send 'Metered connection' "suspended ${stopped[*]}" || true
  fi
}

restore() {
  local resumed=() unit marker
  systemctl --user start unmetered.target
  for marker in "$markers"/*; do
    [ -e "$marker" ] || continue
    unit=${marker##*/}
    if systemctl --user start "$unit"; then
      resumed+=("$unit")
    fi
    rm -f "$marker"
  done
  if [ "${#resumed[@]}" -gt 0 ]; then
    notify-send 'Unmetered connection' "resumed ${resumed[*]}" || true
  fi
}

case $1 in
metered) suspend ;;
unmetered) restore ;;
*)
  echo "Expected metered or unmetered, got $1" >&2
  exit 1
  ;;
esac
