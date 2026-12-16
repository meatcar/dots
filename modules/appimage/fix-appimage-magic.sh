#!/usr/bin/env bash
set -euo pipefail

# Some self-updaters ship AppImages with the type-2 magic ('AI\2' at
# offset 8) zeroed out, so binfmt_misc and appimage-run reject them as
# "Not an AppImage file". Restore the marker on any zeroed file.
dir="${1:-$HOME/AppImages}"
max_retries=30
shopt -s nocaseglob nullglob

snapshot() {
  stat -c '%n %s %y' "$dir" "$dir"/*.appimage 2>/dev/null || true
}

pending=0
errors=()

sweep() {
  pending=0
  errors=()
  for f in "$dir"/*.appimage; do
    [ -f "$f" ] || continue

    # NOTE: Cross-device copies start at 0 bytes and may preallocate zeroes;
    # read bytes 0..10 in one pass so short files do not fail od -j 8.
    header="$(od -An -t x1 -N 11 "$f" 2>/dev/null | tr -d ' \n' || true)"
    case "$header" in
    7f454c46????????414901 | 7f454c46????????414902) ;; # already tagged
    7f454c46????????000000)
      if err="$(printf 'AI\002' | dd of="$f" bs=1 seek=8 count=3 conv=notrunc status=none 2>&1)"; then
        echo "restored AppImage magic: $f"
      else
        pending=1
        errors+=("$f: ${err:-failed to restore AppImage magic}")
        continue
      fi
      ;;
    00000000*)
      pending=1
      errors+=("$f: zeroed ELF header, waiting for write to finish")
      continue
      ;;
    *)
      if [ "${#header}" -lt 22 ]; then
        pending=1
        errors+=("$f: incomplete header (${#header} hex chars)")
      else
        echo "$f: unexpected header ($header), leaving alone" >&2
      fi
      continue
      ;;
    esac

    if [ ! -x "$f" ]; then
      if err="$(chmod u+x "$f" 2>&1)"; then
        echo "restored AppImage executable bit: $f"
      else
        pending=1
        errors+=("$f: ${err:-failed to restore executable bit}")
      fi
    fi
  done
}

# NOTE: Path unit drops events while this runs; resweep until files settle and
# transient ETXTBSY or in-progress copies clear.
retries=0
while :; do
  before="$(snapshot)"
  sweep
  if [ "$pending" -eq 0 ]; then
    retries=0
    sleep 1
    [ "$before" = "$(snapshot)" ] && break
  else
    retries=$((retries + 1))
    if [ "$retries" -ge "$max_retries" ]; then
      printf '%s\n' "${errors[@]}" >&2
      exit 1
    fi
    sleep 1
  fi
done
