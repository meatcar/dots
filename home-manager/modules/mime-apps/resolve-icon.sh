#!/bin/sh
# Resolve an icon from the configured icon theme (following Inherits=),
# falling back to the app's own icon, and emit a 256x256 PNG.
set -eu

if [ -z "${iconName:-}" ] || [ -z "${fallbackIcon:-}" ] || [ -z "${out:-}" ]; then
  echo "resolve-icon: iconName, fallbackIcon, and out must be set" >&2
  exit 1
fi

find_in_theme() {
  dir="$1"
  for path in \
    "$dir/scalable/apps/$iconName.svg" \
    "$dir/512x512/apps/$iconName.svg" \
    "$dir/512x512/apps/$iconName.png" \
    "$dir/256x256/apps/$iconName.svg" \
    "$dir/256x256/apps/$iconName.png" \
    "$dir/128x128/apps/$iconName.svg" \
    "$dir/128x128/apps/$iconName.png" \
    "$dir/96x96/apps/$iconName.svg" \
    "$dir/96x96/apps/$iconName.png" \
    "$dir/64x64/apps/$iconName.svg" \
    "$dir/64x64/apps/$iconName.png" \
    "$dir/48x48/apps/$iconName.svg" \
    "$dir/48x48/apps/$iconName.png"; do
    if [ -r "$path" ]; then
      printf '%s\n' "$path"
      return 0
    fi
  done
  return 1
}

src=""
if [ -n "${themeRoot:-}" ] && [ -n "${themeName:-}" ]; then
  queue="$themeName"
  visited=","
  while [ -n "$queue" ]; do
    theme="${queue%%,*}"
    if [ "$theme" = "$queue" ]; then
      queue=""
    else
      queue="${queue#*,}"
    fi
    [ -n "$theme" ] || continue
    case "$visited" in
    *",$theme,"*) continue ;;
    esac
    visited="${visited}${theme},"

    theme_dir="$themeRoot/$theme"
    [ -d "$theme_dir" ] || continue

    if found="$(find_in_theme "$theme_dir")"; then
      src="$found"
      break
    fi

    if [ -r "$theme_dir/index.theme" ]; then
      inherits="$(sed -n 's/^Inherits=//p' "$theme_dir/index.theme" | head -n 1 | tr -d '\r')"
      if [ -n "$inherits" ]; then
        queue="${queue:+$queue,}$inherits"
      fi
    fi
  done
fi

if [ -z "$src" ]; then
  if [ ! -r "$fallbackIcon" ]; then
    echo "resolve-icon: icon '$iconName' not found in theme '${themeName:-<none>}' and fallback '$fallbackIcon' is unreadable" >&2
    exit 1
  fi
  src="$fallbackIcon"
fi

case "$src" in
*.svg)
  rsvg-convert -w 256 -h 256 "$src" -o "$out"
  ;;
*)
  magick "$src" -resize 256x256 "png:$out"
  ;;
esac
