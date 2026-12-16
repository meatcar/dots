#!/bin/sh
# Largest directories under the persisted trees, biggest first, as a compact list.
# A directory is left out when one subdirectory holds >= 95% of it.
# Usage: dirs.sh [min_mib]   (default 700)
set -eu

min_mib=${1:-700}
err=$(mktemp)
trap 'rm -f "$err"' EXIT

tree() {
  root=$1
  shift
  du -k -d 5 "$@" "$root" 2>>"$err" | sort -rn | awk -F'\t' -v root="$root" -v min="$min_mib" '
    function h(k) { return k >= 1048576 ? sprintf("%.1fG", k / 1048576) : sprintf("%dM", k / 1024) }
    NR == 1 { printf "== %s %s (dirs >= %dM, depth <= 5)\n@ dir:%s %d\n", root, h($1), min, root, $1 / 1024; next }
    $1 >= min * 1024 { n++; size[n] = $1; path[n] = $2 }
    END {
      for (i = 1; i <= n; i++) {
        for (j = 1; j <= n; j++)
          if (index(path[j], path[i] "/") == 1 && size[j] >= 0.95 * size[i]) break
        if (j > n) { p = path[i]; sub("^" root "/", "", p); printf "%7s  %s\n@ dir:%s %d\n", h(size[i]), p, path[i], size[i] / 1024 }
      }
    }'
}

tree /persist/home/meatcar -x
tree /persist/git

echo "== /persist depth 1"
du -k -d 1 /persist 2>>"$err" | sort -rn | awk '$1 >= 1024 { printf "%7.1fG  %s\n", $1 / 1048576, $2 }'

printf '== unreadable without sudo (%s du errors):\n' "$(wc -l <"$err")"
sed -n "s/^du: cannot [a-z ]* '\([^']*\)'.*/\1/p" "$err" |
  awk -F/ 'NF <= 4 { sub("/$", ""); print; next } { print "/" $2 "/" $3 "/" $4 "/\t" $5 }' | sort -u |
  awk -F'\t' '$1 != last { if (NR > 1) print ""; printf "  %s", $1; last = $1 } NF > 1 { printf " %s", $2 } END { print "" }'
