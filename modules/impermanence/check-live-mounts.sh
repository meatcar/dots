#!/bin/sh
# Block live NixOS switches from bind-mounting a new /persist path over a
# directory with open file descriptors (split-brain writes to hidden rootfs)
# or over non-empty rootfs data when the /persist target is still empty.
set -eu

incoming=${1:-}
action=${2:-}

case "$action" in
boot | dry-activate) exit 0 ;;
esac

if [ -z "$incoming" ] || [ ! -d "$incoming/etc/systemd/system" ]; then
  exit 0
fi

# Skip in installers/chroots where /persist is not mounted.
if ! mountpoint -q /persist; then
  exit 0
fi

has_content() {
  path=$1
  if [ -d "$path" ]; then
    [ -n "$(find "$path" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]
  elif [ -f "$path" ]; then
    [ -s "$path" ]
  else
    return 1
  fi
}

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

candidates="$tmpdir/candidates"
: >"$candidates"

# Extract What=/persist/... and Where=/... from bind-mount units in the
# incoming system generation. Follow the generation's system-units symlink.
find -H "$incoming/etc/systemd/system" -maxdepth 1 -name '*.mount' -exec awk '
    BEGINFILE { what = ""; where = ""; is_bind = 0 }
    /^What=\/persist\// { what = substr($0, 6) }
    /^Where=\// { where = substr($0, 7) }
    /^Options=/ {
      opts = substr($0, 9)
      if (opts ~ /(^|,)bind(,|$)/) is_bind = 1
    }
    ENDFILE {
      if (is_bind && what != "" && where != "") {
        printf "%s\t%s\n", what, where
      }
    }
  ' {} + |
  while IFS="$(printf '\t')" read -r what where; do
    if mountpoint -q "$where"; then
      continue
    fi
    if [ ! -e "$where" ]; then
      continue
    fi
    printf '%s\t%s\n' "$what" "$where" >>"$candidates"
  done

if [ ! -s "$candidates" ]; then
  exit 0
fi

fd_list="$tmpdir/fds"
# Short-lived processes can disappear while walking /proc; ignore find errors.
find /proc -maxdepth 3 \
  \( -path '/proc/[0-9]*/fd/*' -o -path '/proc/[0-9]*/cwd' -o -path '/proc/[0-9]*/exe' \) \
  -printf '%p\t%l\n' 2>/dev/null >"$fd_list" || true

failed=0

while IFS="$(printf '\t')" read -r what where; do
  pids=$(
    awk -F '\t' -v target="$where" '
      BEGIN { prefix = target "/" ; plen = length(prefix) }
      $2 == target || substr($2, 1, plen) == prefix {
        split($1, p, "/")
        if (!(p[3] in seen)) {
          seen[p[3]] = 1
          print p[3]
        }
      }
    ' "$fd_list"
  )

  if [ -n "$pids" ]; then
    failed=1
    printf '\nERROR: %s is about to be bind-mounted from %s while processes hold open files there:\n' \
      "$where" "$what" >&2
    for pid in $pids; do
      comm=$(cat "/proc/$pid/comm" 2>/dev/null || printf '?')
      printf '  pid %s (%s)\n' "$pid" "$comm" >&2
    done
    printf 'Mounting over a live directory causes running apps to keep writing to hidden rootfs files until restart.\n' >&2
    printf 'Quit those apps, copy any needed state to %s, then re-run the switch.\n' "$what" >&2
    continue
  fi

  if has_content "$where"; then
    if ! has_content "$what"; then
      failed=1
      printf '\nERROR: %s has existing files on rootfs, but %s is empty or missing.\n' \
        "$where" "$what" >&2
      printf 'Mounting now would hide existing files underneath the empty persist directory.\n' >&2
      printf 'Copy %s into %s first, then re-run the switch.\n' "$where" "$what" >&2
    else
      printf 'Note: %s is non-empty on rootfs and will be shadowed by %s (no open files detected).\n' \
        "$where" "$what" >&2
    fi
  fi
done <"$candidates"

if [ "$failed" -ne 0 ]; then
  printf '\nYou can also run "nh os boot" and reboot, or bypass with NIXOS_NO_CHECK=1.\n' >&2
  exit 1
fi
