#!/bin/sh
# Exercise both system hooks without mounting anything or writing kernel state.
set -eu

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf 'Signature: 8a477f597d28d172789f06886806bc55\n' >"$tmp/CACHEDIR.TAG"

# NixOS links both the unit directory and the individual mount files.
generation="$tmp/generation"
live="$tmp/live data"
mkdir -p "$generation/etc/systemd" "$tmp/units" "$live"
ln -s "$tmp/units" "$generation/etc/systemd/system"
ln -s "$tmp/unit" "$tmp/units/data.mount"
printf '[Mount]\nOptions=bind\nWhat=/persist/%s\nWhere=%s\n' "${tmp##*/}" "$live" >"$tmp/unit"
cat - "$1" >"$tmp/check" <<'EOF'
mountpoint() { [ "$2" = /persist ]; }
EOF
sh "$tmp/check" "$generation" switch
echo data >"$live/state"
sh "$tmp/check" "$generation" boot
if sh "$tmp/check" "$generation" switch 2>"$tmp/error"; then
  echo "live switch accepted uncopied data" >&2
  exit 1
fi
grep -qF "$live has existing files" "$tmp/error"
if sh "$tmp/check" "$generation" test 3<"$live/state" 2>"$tmp/error"; then
  echo "live test accepted an open file" >&2
  exit 1
fi
grep -qF "processes hold open files" "$tmp/error"

# Simulate systemd-sleep's two phases with an unchanged second argument.
sed -e "s|^shrinker=.*|shrinker=$tmp/shrinker|" \
  -e "s|^state=.*|state=$tmp/state|" \
  -e "s|/proc/sys/vm/drop_caches|$tmp/drop_caches|g" \
  -e 's/^  sync$/  :/' "$2" >"$tmp/prep"
echo Y >"$tmp/shrinker"
: >"$tmp/drop_caches"
SYSTEMD_SLEEP_ACTION=suspend sh "$tmp/prep" pre suspend-then-hibernate
test ! -s "$tmp/drop_caches"
test "$(cat "$tmp/shrinker")" = Y
SYSTEMD_SLEEP_ACTION=hibernate sh "$tmp/prep" pre suspend-then-hibernate
test "$(cat "$tmp/drop_caches")" = 3
test "$(cat "$tmp/shrinker")" = N
SYSTEMD_SLEEP_ACTION=hibernate sh "$tmp/prep" post suspend-then-hibernate
test "$(cat "$tmp/shrinker")" = Y
test ! -e "$tmp/state"

# Standalone hibernation still works when the environment variable is absent.
unset SYSTEMD_SLEEP_ACTION
sh "$tmp/prep" pre hibernate
test "$(cat "$tmp/shrinker")" = N
sh "$tmp/prep" post hibernate
test "$(cat "$tmp/shrinker")" = Y
