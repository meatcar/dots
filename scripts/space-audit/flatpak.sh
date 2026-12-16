#!/bin/sh
# Flatpak runtimes that no installed app or used runtime refers to, read from flatpak metadata.
# Mirrors what `flatpak uninstall --unused` would offer, without running it.
set -eu
export LC_ALL=C

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

flatpak list --columns=ref,size,installation >"$tmp/installed"
flatpak list --app --columns=ref,installation >"$tmp/apps"

# Each app and the runtimes it uses declare extension points: "<id> <subdirectories> <version>" per line.
# A section without version(s) applies to the branch of the ref that declares it ($1).
extensions() {
  awk -v branch="${1##*/}" '
    function flush(i, n, vs) {
      if (id == "") return
      n = split(vers == "" ? branch : vers, vs, ";")
      for (i = 1; i <= n; i++) if (vs[i] != "") print id, subdirs, vs[i]
      id = ""; vers = ""; subdirs = "false"
    }
    /^\[/ { flush() }
    /^\[Extension / { id = $2; sub(/\]$/, "", id); next }
    { k = $0; v = $0; sub(/ *=.*/, "", k); sub(/^[^=]*= */, "", v) }
    id && k == "subdirectories" { subdirs = v }
    id && (k == "version" || k == "versions") { vers = vers ";" v }
    END { flush() }'
}

: >"$tmp/runtimes"
while IFS="$(printf '\t')" read -r ref inst; do
  meta=$(flatpak info --"$inst" --show-metadata "$ref" </dev/null)
  printf '%s\n' "$meta" | extensions "$ref" >>"$tmp/ext"
  rt=$(printf '%s\n' "$meta" | sed -n 's/^runtime *= *//p' | head -n 1)
  printf '%s\t%s\n' "$rt" "$inst" >>"$tmp/runtimes"
done <"$tmp/apps"
while IFS="$(printf '\t')" read -r rt inst; do
  flatpak info --"$inst" --show-metadata "$rt" </dev/null | extensions "$rt" >>"$tmp/ext"
done <"$tmp/runtimes"

cut -f1 "$tmp/runtimes" | sort -u >"$tmp/used"
sort -u -o "$tmp/ext" "$tmp/ext"

echo "flatpak refs not used by any app, its runtime, or their extension points:"
awk -F'\t' -v used="$tmp/used" -v ext="$tmp/ext" '
  BEGIN {
    while ((getline l < used) > 0) u[l] = 1
    while ((getline l < ext) > 0) { split(l, e, " "); n++; eid[n] = e[1]; esub[n] = e[2]; ever[n] = e[3] }
  }
  FILENAME == apps { app[$1] = 1; next }
  $1 in app || $1 in u { next }
  {
    ref = $1; split(ref, r, "/"); id = r[1]; br = r[3]
    for (i = 1; i <= n; i++)
      if (br == ever[i] && (id == eid[i] || (esub[i] == "true" && index(id, eid[i] ".") == 1))) next
    sz = $2; v = sz + 0
    if (sz ~ /GB/) v *= 1000; else if (sz ~ /kB/) v /= 1000; else if (sz ~ /bytes/) v /= 1e6
    total += v; printf "  %-50s %10s  (%s)\n", ref, sz, $3
  }
  END { printf "  total %.0f MB\n", total }' apps="$tmp/apps" "$tmp/apps" "$tmp/installed"
