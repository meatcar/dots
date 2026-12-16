#!/bin/sh
# Exercise the live mount guard without mounting anything or writing kernel state.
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
