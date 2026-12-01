#!/bin/sh
# Run every space-audit script; print each section with its run time, then a one-line snapshot of
# the sizes the scripts report ("@ <key> <MiB>" lines). Given the previous snapshot line on stdin,
# also print every size that changed by at least 1 GiB since then.
# Usage: all.sh [-]   (- reads the previous snapshot line from stdin)
set -u

here=$(dirname "$0")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
: >"$tmp/prev"
[ "${1:-}" = - ] && cat >"$tmp/prev"

status=0
for s in fs dirs nix-store git-repos flatpak caches; do
  start=$(date +%s)
  printf '\n### %s\n' "$s"
  "$here/$s.sh" </dev/null >"$tmp/out"
  rc=$?
  grep -v '^@ ' "$tmp/out"
  grep '^@ ' "$tmp/out" >>"$tmp/snap"
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: $s.sh failed; run it alone to see why"
    status=1
  fi
  printf '(%ss)\n' $(($(date +%s) - start))
done

printf '\n### snapshot (MiB; copy this line into the artifact section)\n'
awk -v now="$(date +%Y-%m-%dT%H:%M)" '
  { v = $NF; $NF = ""; sub(/^@ /, ""); sub(/ $/, ""); gsub(/ /, "_")
    gsub(/\/persist\/home\/meatcar|\/home\/meatcar/, "~"); gsub(/\/persist\/git/, "/git"); line = line " " $0 "=" v }
  END { print "space-audit-snapshot " now line }' "$tmp/snap" | tee "$tmp/cur"

if [ "${1:-}" = - ]; then
  if ! grep -m 1 '^space-audit-snapshot ' "$tmp/prev" | cat - "$tmp/cur" | awk '
    function g(m) { return sprintf("%.1fG", m / 1024) }
    {
      for (i = 3; i <= NF; i++) {
        k = $i; sub(/=[^=]*$/, "", k); v = $i; sub(/.*=/, "", v)
        if (NR == 1) prev[k] = v; else cur[k] = v
      }
    }
    NR == 1 { when = $2 }
    END {
      if (NR < 2) exit 1
      printf "\n### growth since %s (changes >= 1 GiB; new = not listed last time; gone = below the listing minimum now)\n", when
      for (k in cur) {
        p = k in prev ? prev[k] : 0
        if (cur[k] - p >= 1024 || p - cur[k] >= 1024)
          printf "%s\t  %+6.1fG  %6s -> %-6s %s\n", k, (cur[k] - p) / 1024, k in prev ? g(p) : "new", g(cur[k]), k | "sort | cut -f2"
      }
      for (k in prev) if (!(k in cur) && prev[k] >= 1024)
        printf "%s\t  %7s  %6s -> %-6s %s\n", k, "", g(prev[k]), "gone", k | "sort | cut -f2"
    }'; then
    echo "ERROR: stdin held no space-audit-snapshot line; growth not computed"
    status=1
  fi
fi
exit "$status"
