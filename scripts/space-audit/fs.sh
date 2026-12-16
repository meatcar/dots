#!/bin/sh
# Filesystem totals for watson: df per filesystem, btrfs allocation, swapfile.
set -eu

df -h -x tmpfs -x devtmpfs -x overlay -x efivarfs --output=source,fstype,size,used,avail,pcent |
  awk 'NR == 1 || !seen[$1]++'

btrfs filesystem usage -b / 2>&1 | awk '
  function g(b) { return sprintf("%.1f", b / 1073741824) }
  /Device size:/        { size = $3 }
  /Device allocated:/   { alloc = $3 }
  /Device unallocated:/ { unalloc = $3 }
  /^ *Used:/            { used = $2 }
  /Free \(estimated\):/ { free = $3; min = $5; sub(/\)/, "", min) }
  /^Data,/ || /^Metadata,/ {
    match($0, /Size:[0-9]+/); s = substr($0, RSTART + 5, RLENGTH - 5)
    match($0, /Used:[0-9]+/); u = substr($0, RSTART + 5, RLENGTH - 5)
    if ($0 ~ /^Data/) { data = g(u) "/" g(s); du = u } else { meta = g(u) "/" g(s); mu = u }
  }
  END {
    m = 1048576
    printf "@ btrfs.used %d\n@ btrfs.free %d\n@ btrfs.data %d\n@ btrfs.metadata %d\n", used / m, free / m, du / m, mu / m
    printf "btrfs GiB: size %s used %s allocated %s unallocated %s free_est %s (min %s)\n", g(size), g(used), g(alloc), g(unalloc), g(free), g(min)
    printf "btrfs chunks GiB used/size: data %s metadata %s\n", data, meta
  }'

swap=/.swap/swapfile
if [ -e "$swap" ]; then
  printf 'swapfile %s: %s (hibernation, see systems/watson/disko.nix)\n' "$swap" "$(du -h --apparent-size "$swap" | cut -f1)"
fi
printf 'ram: %s\n' "$(free -h | awk '/^Mem:/ { print $2 }')"
