#!/bin/sh
set -eu
for candidate in node bun \
  "$HOME/.nix-profile/bin/node" "$HOME/.nix-profile/bin/bun" \
  "$HOME/.bun/bin/bun" /opt/homebrew/bin/node /opt/homebrew/bin/bun \
  /usr/local/bin/node /usr/local/bin/bun; do
  if command -v "$candidate" >/dev/null 2>&1; then
    exec "$candidate" "$HOME/.local/lib/amp-acp/index.js" "$@"
  fi
done
echo "amp-acp: neither node nor bun found on PATH" >&2
exit 127
