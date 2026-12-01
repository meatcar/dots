#!/bin/sh
# Nix store split by what keeps each path alive, from NAR sizes. Each path counts once, in the first
# part that holds it: runtime, older generations, auto GC roots (dev shells, result links),
# kept only by keep-outputs/keep-derivations.
# NOTE: never use `nix-store --gc` or `--print-roots`: both unlink stale auto GC roots.
# Usage: nix-store.sh [top_n]   (default 8)
set -eu
export LC_ALL=C

top=${1:-8}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tab=$(printf '\t')

store_path() { realpath -e "$1" 2>/dev/null | sed -n 's#^\(/nix/store/[^/]*\).*#\1#p'; }
closure() { xargs -r nix path-info -r | sort -u; }

for l in /run/current-system /run/booted-system /nix/var/nix/profiles/system /nix/var/nix/profiles/default \
  "$HOME/.local/state/nix/profiles/profile" "$HOME/.local/state/home-manager/gcroots/current-home"; do
  store_path "$l"
done | sort -u >"$tmp/rt-roots"

find /nix/var/nix/profiles "$HOME/.local/state/nix/profiles" -maxdepth 3 -name '*-link' -type l |
  while read -r l; do store_path "$l"; done | sort -u | comm -23 - "$tmp/rt-roots" >"$tmp/old-roots"

# Auto roots point at links in project dirs; direnv layouts are named by sha1 of the project dir.
layouts=$HOME/.cache/direnv/layouts
find "$HOME" /git /persist/git -maxdepth 7 \( -name node_modules -o -name .git -o -name .jj -o -name .cache \
  -o -name .local -o -name .direnv \) -prune -o -name .envrc -print 2>/dev/null |
  while read -r f; do
    d=${f%/.envrc}
    printf '%s\t%s\n' "$(printf %s "$d" | sha1sum | cut -c1-40)" "$d"
  done | sort -u -t "$tab" -k1,1 >"$tmp/envrc"
for l in /nix/var/nix/gcroots/auto/*; do
  [ -L "$l" ] || continue
  link=$(readlink "$l")
  p=$(store_path "$l")
  [ -n "$p" ] || continue
  case $link in
  "$layouts"/*)
    h=${link#"$layouts"/}
    h=${h%%/*}
    label=$(awk -F'\t' -v h="$h" '$1 == h { print $2 }' "$tmp/envrc")
    label=${label:-"direnv layout $h (no .envrc found)"}
    ;;
  *) label=$link ;;
  esac
  printf '%s\t%s\n' "$label" "$p"
done | sed "s#$HOME#~#" | sort -u >"$tmp/auto-roots"

nix path-info --all -s | awk -v OFS='\t' '{ print $1, $2 }' >"$tmp/all"
closure <"$tmp/rt-roots" >"$tmp/rt"
closure <"$tmp/old-roots" >"$tmp/old"
cut -f1 "$tmp/auto-roots" | uniq | while read -r label; do
  awk -F'\t' -v l="$label" '$1 == l { print $2 }' "$tmp/auto-roots" | closure | awk -v l="$label" '{ print l "\t" $0 }'
done >"$tmp/auto"

awk -F'\t' -v rt="$tmp/rt" -v old="$tmp/old" -v auto="$tmp/auto" -v roots="$tmp/auto-roots" -v kept="$tmp/kept" '
  function gib(b) { return sprintf("%.1f", b / 1073741824) }
  function mib(b) { return int(b / 1048576) }
  FILENAME == rt { part[$1] = 1; next }
  FILENAME == old { if (!($1 in part)) part[$1] = 2; next }
  FILENAME == roots { nroots[$1]++; next }
  FILENAME == auto {
    if (part[$2] == 1 || part[$2] == 2) next
    part[$2] = 3; holders[$2]++; holder[$2] = $1; next
  }
  { size[$1] = $2 }
  END {
    split("runtime (system, boot, user profile, home-manager)|older generations only|auto GC roots only (dev shells, result links)|kept only by keep-outputs/keep-derivations|.drv files kept by keep-derivations", name, "|")
    split("runtime|oldgens|autoroots|keptonly|drv", key, "|")
    for (p in size) {
      c = p in part ? part[p] : (p ~ /\.drv$/ ? 5 : 4)
      s[c] += size[p]; n[c]++; total += size[p]; count++
      if (c == 3) { if (holders[p] == 1) own[holder[p]] += size[p]; else shared += size[p] }
      if (c == 4) print size[p] "\t" p > kept
    }
    printf "%-52s %6s GiB NAR %6d paths\n", "store total", gib(total), count
    for (c = 1; c <= 5; c++) printf "%d %-50s %6s GiB NAR %6d paths\n", c, name[c], gib(s[c]), n[c]
    print "@ nix.total " mib(total)
    for (c = 1; c <= 5; c++) print "@ nix." key[c] " " mib(s[c])
    printf "part 3 by root, NAR held by that root alone (%s GiB shared by several):\n", gib(shared)
    for (l in own) if (own[l] >= 104857600) {
      printf "%s\t  %5sG  %s (%d roots)\n", own[l], gib(own[l]), l, nroots[l] | "sort -rn | cut -f2"
      snap = snap sprintf("@ nix.root:%s %d\n", l, mib(own[l]))
    }
    close("sort -rn | cut -f2"); printf "%s", snap
  }' "$tmp/rt" "$tmp/old" "$tmp/auto-roots" "$tmp/auto" "$tmp/all"

gc_days=$(systemctl cat nix-gc.service 2>/dev/null | sed -n 's/^ExecStart=//p' | xargs -r cat 2>/dev/null |
  sed -n 's/.*--delete-older-than \([0-9]*\)d.*/\1/p' | head -n 1)
current=$(readlink /nix/var/nix/profiles/system)
current=${current#system-}
printf 'system generations (nix-gc deletes non-current ones older than %sd):\n' "${gc_days:-?}"
find /nix/var/nix/profiles -maxdepth 1 -name 'system-*-link' -printf '%f\t%T@\t%l\n' |
  sed 's/^system-\([0-9]*\)-link/\1/' | sort -n |
  while IFS="$tab" read -r gen t target; do
    t=${t%.*}
    if [ "$gen-link" = "$current" ]; then
      gc=current
    elif [ -n "$gc_days" ]; then
      gc="GC from $(date -d "@$((t + gc_days * 86400))" +%F)"
    else
      gc="GC date unknown"
    fi
    printf '%s\t%s\t%s\t%s\n' "$gen" "$(date -d "@$t" +%F)" "${target##*-}" "$gc"
  done |
  awk -F'\t' '
    function flush() {
      if (first == "") return
      printf "  gens %-6s %-22s nixos %-14s %s\n", first == last ? first : first "-" last,
        d0 == d1 ? d0 : d0 ".." d1, ver, g0 == g1 ? g0 : g0 ".." substr(g1, 9)
    }
    $3 != ver || $4 == "current" || g1 == "current" { flush(); first = $1; d0 = $2; ver = $3; g0 = $4 }
    { last = $1; d1 = $2; g1 = $4 }
    END { flush() }'
printf 'dangling auto gc roots (read-only, left alone): %s\n' "$(find -L /nix/var/nix/gcroots/auto -mindepth 1 -maxdepth 1 -type l | wc -l)"
printf 'nix.conf: %s\n' "$(grep -E '^(keep-outputs|keep-derivations|auto-optimise-store|min-free|max-free) ' /etc/nix/nix.conf | tr -s ' ' | paste -sd ';' -)"

echo "top $top of part 4 (NAR MiB):"
sort -rn "$tmp/kept" | head -n "$top" |
  awk -F'\t' '{ n = $2; sub("^/nix/store/[a-z0-9]{32}-", "", n); printf "  %6d  %s\n", $1 / 1048576, n }'
