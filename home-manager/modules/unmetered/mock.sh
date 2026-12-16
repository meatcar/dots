#!/usr/bin/env bash
# Prepended to apply.sh by the private-bus fixture.
systemctl() {
  case $* in
  "--user show -p ConsistsOf --value unmetered.target") echo 'active.service idle.service' ;;
  "--user --quiet is-active active.service") return 0 ;;
  "--user --quiet is-active idle.service") return 3 ;;
  "--user start "* | "--user stop "*) echo "$2 $3" >>"$XDG_RUNTIME_DIR/log" ;;
  *)
    echo "Unexpected systemctl $*" >&2
    exit 1
    ;;
  esac
}
notify-send() {
  echo "$*" >>"$XDG_RUNTIME_DIR/log"
}
