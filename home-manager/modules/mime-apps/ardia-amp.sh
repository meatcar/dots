# shellcheck shell=bash
browser=$1
profile=$2
data=${XDG_DATA_HOME:-"$HOME/.local/share"}/ardia-gpui
chromium=$data/Chromium

fail() {
  printf 'Amp (Ardia): %s\n' "$1" >&2
  notify-send --urgency=critical 'Amp (Ardia)' "$1"
  exit 1
}

# Chromium would silently create an empty profile if the directory went away.
[ -f "$chromium/$profile/Preferences" ] ||
  fail "Missing Ardia profile '$profile'. Check the Amp launcher configuration."

# Let the normal Ardia shell own the data directory, even after a cold start.
# The WebUI invocation hands --app to that process via Chromium's singleton.
ready() {
  [ -S "$chromium/SingletonSocket" ] &&
    read -r pid <"$data/ardia.lock" && kill -0 "$pid" 2>/dev/null &&
    [ "$(readlink "$chromium/SingletonLock")" = "$(uname -n)-$pid" ]
}

if ! ready; then
  "$browser" &
  for _ in {1..150}; do
    ready && break
    sleep 0.1
  done
  ready || fail 'Ardia did not finish starting. Open Ardia and try again.'
fi

exec "$browser" --ardia-shell=webui --user-data-dir="$chromium" \
  --profile-directory="$profile" --app=https://ampcode.com/
