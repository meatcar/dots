#!/bin/sh
# Nix store split into runtime closure, build-time outputs, and .drv files, from NAR sizes.
# NOTE: never use `nix-store --gc` or `--print-roots`: both unlink stale auto GC roots.
# Usage: nix-store.sh [top_n]   (default 12)
set -eu
export LC_ALL=C

top=${1:-12}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

roots=$tmp/roots
dangling=0
for l in /run/current-system /run/booted-system /nix/var/nix/profiles/system-*-link \
  /nix/var/nix/gcroots/auto/* "$HOME"/.local/state/nix/profiles/*-link; do
  [ -L "$l" ] || continue
  if target=$(realpath -e "$l" 2>/dev/null); then
    case $target in /nix/store/*) echo "$target" >>"$roots" ;; esac
  else
    dangling=$((dangling + 1))
    echo "dangling gc root (read-only, left alone): $l -> $(readlink "$l")"
  fi
done
sort -u -o "$roots" "$roots"

nix path-info --all -s | awk '{ print $1 "\t" $2 }' | sort >"$tmp/all"
xargs nix path-info -r <"$roots" | sort -u >"$tmp/runtime"
join -t "$(printf '\t')" -v 1 "$tmp/all" "$tmp/runtime" >"$tmp/other"

gib() { awk -v l="$1" '{ s += $2; n++ } END { printf "%-32s %6.1f GiB NAR  %6d paths\n", l, s / 1073741824, n }'; }
gib "store total" <"$tmp/all"
join -t "$(printf '\t')" "$tmp/all" "$tmp/runtime" | gib "runtime closure ($(wc -l <"$roots") roots)"
grep -v '\.drv	' "$tmp/other" | gib "build-time outputs (not runtime)"
grep '\.drv	' "$tmp/other" | gib ".drv files"

printf 'system generations: %s; dangling auto gc roots: %s\n' \
  "$(find /nix/var/nix/profiles -maxdepth 1 -name 'system-*-link' | wc -l)" "$dangling"
printf 'nix.conf: %s\n' "$(grep -E '^(keep-outputs|keep-derivations|auto-optimise-store|min-free|max-free) ' /etc/nix/nix.conf | tr -s ' ' | paste -sd ';' -)"

echo "top $top build-time outputs (NAR MiB):"
grep -v '\.drv	' "$tmp/other" | sort -t "$(printf '\t')" -k2,2rn | head -n "$top" |
  awk -F'\t' '{ n = $1; sub("^/nix/store/[a-z0-9]{32}-", "", n); printf "  %6d  %s\n", $2 / 1048576, n }'
