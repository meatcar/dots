#!/bin/sh
# Git object storage per repository: packs, loose objects, and bytes duplicated across packs.
# Usage: git-repos.sh [min_mib] [dir...]   (default 300, /persist/git ~/Sync)
set -eu
export LC_ALL=C

min_mib=${1:-300}
[ $# -gt 0 ] && shift
[ $# -gt 0 ] || set -- /persist/git "$HOME/Sync"
list=$(mktemp)
trap 'rm -f "$list"' EXIT

# Prints "<objects> <bytes>": objects stored in more than one pack, bytes beyond their smallest copy.
pack_dupes() {
  for idx in "$1"/objects/pack/*.idx; do
    end=$(($(stat -c %s "${idx%.idx}.pack") - 20))
    git show-index <"$idx" | sort -n | awk -v end="$end" '
      NR > 1 { print oid, $1 - off } { off = $1; oid = $2 } END { print oid, end - off }'
  done | awk '{ n[$1]++; s[$1] += $2; if (!($1 in m) || $2 < m[$1]) m[$1] = $2 }
    END { for (o in n) if (n[o] > 1) { c++; w += s[o] - m[o] } printf "%d %d\n", c, w }'
}

find "$@" -maxdepth 7 \( -name node_modules -o -name .direnv \) -prune -o \
  \( -name .git -o -path '*/.jj/repo/store/git' \) -print 2>/dev/null |
  while read -r g; do git --git-dir="$g" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || :; done |
  while read -r gd; do printf '%s\t%s\n' "$(stat -c %d:%i "$gd")" "$gd"; done |
  sort -s -u -t "$(printf '\t')" -k1,1 | cut -f2 | while read -r gd; do
  git --git-dir="$gd" count-objects -v | awk -v gd="$gd" '
      { v[$1] = $2 } END { printf "%d\t%d\t%d\t%d\t%s\n", v["size-pack:"] + v["size:"], v["size-pack:"], v["packs:"], v["size:"], gd }'
done | sort -rn | awk -v min="$min_mib" '$1 >= min * 1024' >"$list"

printf 'git object stores >= %sM under %s (MiB; dup = bytes in packs beyond one copy per object):\n' "$min_mib" "$*"
printf '  %6s %6s %5s %6s %12s  %s\n' total packed packs loose dup repo
while IFS="$(printf '\t')" read -r total packed packs loose gd; do
  dup=-
  if [ "$packs" -gt 1 ]; then
    d=$(pack_dupes "$gd")
    dup="$((${d#* } / 1048576))M/${d% *}obj"
  fi
  printf '  %6d %6d %5d %6d %12s  %s\n@ git:%s %d\n' $((total / 1024)) $((packed / 1024)) "$packs" $((loose / 1024)) "$dup" "${gd%/.git}" \
    "${gd%/.git}" $((total / 1024))
done <"$list"
