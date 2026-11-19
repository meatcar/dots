#!/bin/sh
# Run every space-audit script; print each section with its run time.
set -u

here=$(dirname "$0")
status=0
for s in fs dirs nix-store git-repos flatpak caches; do
  start=$(date +%s)
  printf '\n### %s\n' "$s"
  if ! "$here/$s.sh"; then
    echo "ERROR: $s.sh failed; run it alone to see why"
    status=1
  fi
  printf '(%ss)\n' $(($(date +%s) - start))
done
exit "$status"
