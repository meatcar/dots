#!/bin/sh
set -eu

tmp=$1

runtime=""
for candidate in node bun \
  "$HOME/.nix-profile/bin/node" "$HOME/.nix-profile/bin/bun" \
  "$HOME/.bun/bin/bun" /opt/homebrew/bin/node /opt/homebrew/bin/bun \
  /usr/local/bin/node /usr/local/bin/bun; do
  if command -v "$candidate" >/dev/null 2>&1; then
    runtime=$candidate
    break
  fi
done

if [ -z "$runtime" ]; then
  echo "error: neither node nor bun found on remote PATH" >&2
  exit 1
fi

"$runtime" "$tmp/patch-t3-settings.mjs" --options-file "$tmp/options.json"

if [ ! -f "$tmp/revert" ]; then
  amp_found=0
  for amp_bin in amp "$HOME/.nix-profile/bin/amp" "$HOME/.local/bin/amp" /opt/homebrew/bin/amp /usr/local/bin/amp; do
    if command -v "$amp_bin" >/dev/null 2>&1; then
      amp_found=1
      break
    fi
  done
  if [ "$amp_found" -eq 0 ]; then
    echo "warning: 'amp' CLI was not found on remote PATH; install Amp CLI for this provider to run" >&2
  fi
  if [ -x "$HOME/.amp/bin/amp" ]; then
    echo "note: stale $HOME/.amp/bin/amp exists; amp-acp SDK fallback prefers it over PATH" >&2
  fi
fi
