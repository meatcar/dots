#!/bin/sh
# Regenerable data: build output dirs in repos, user caches, stale AppImage extractions, podman images.
# Usage: caches.sh [top_n]   (default 8)
set -eu
export LC_ALL=C

top=${1:-8}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
h() { awk '{ k = $1; $1 = ""; printf "  %7s %s\n", (k >= 1048576 ? sprintf("%.1fG", k / 1048576) : sprintf("%dM", k / 1024)), $0 }'; }

find /persist/git /persist/home/meatcar \( -path '*/.local/share/containers' -o -path /persist/home/meatcar/.cache \) -prune -o \
  -type d \( -name node_modules -o -name target -o -name .direnv -o -name .next -o -name dist \
  -o -name .venv -o -name .terraform -o -name .turbo -o -name result -o -name .wrangler \
  -o -name .svelte-kit -o -name test-results -o -name playwright-report -o -name .devenv \
  -o -name debug-artifacts -o -name .cache -o -name .pio \) -prune -print0 2>/dev/null >"$tmp/build"
xargs -0 -r du -sk <"$tmp/build" 2>/dev/null | sort -rn >"$tmp/build-du"
awk '{ s += $1; n++ } END { printf "build, test, and cache dirs in repos and home: %d dirs, %.1fG; top %d:\n@ cache:build-dirs %d\n", n, s / 1048576, top, s / 1024 }' top="$top" "$tmp/build-du"
head -n "$top" "$tmp/build-du" | h

echo "$HOME/.cache, Trash, bottles/temp, top $top:"
du -sk "$HOME"/.cache/* "$HOME"/.local/share/Trash "$HOME"/.local/share/bottles/temp 2>/dev/null |
  sort -rn | head -n "$top" | h

dir=$HOME/.cache/appimage-run
if [ -d "$dir" ]; then
  for a in "$HOME"/AppImages/*.appimage "$HOME"/AppImages/*.AppImage; do
    [ -f "$a" ] && sha256sum "$a" | cut -d' ' -f1
  done | sort -u >"$tmp/live"
  echo "appimage-run extractions (stale = no AppImage in ~/AppImages hashes to it):"
  for d in "$dir"/*/; do
    d=${d%/}
    state=stale
    grep -qx "${d##*/}" "$tmp/live" && state=live
    printf '%s %s %s\n' "$(du -sk "$d" | cut -f1)" "$state" "$d"
  done | h
fi

echo "rootless podman:"
CONTAINER_HOST=unix:///run/user/$(id -u)/podman/podman.sock \
  podman system df --format '  {{.Type}}: {{.Total}} total, {{.Active}} active, {{.Size}}, reclaimable {{.Reclaimable}}'
CONTAINER_HOST=unix:///run/user/$(id -u)/podman/podman.sock \
  podman ps -a --format '{{.ImageID}}' | sort -u >"$tmp/used-images"
CONTAINER_HOST=unix:///run/user/$(id -u)/podman/podman.sock \
  podman images --format '{{.ID}} {{.Repository}}:{{.Tag}} {{.Size}}' |
  while read -r id name size; do
    grep -qx "$id" "$tmp/used-images" || printf '  no container uses: %s (%s)\n' "$name" "$size"
  done
