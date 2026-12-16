#!/bin/sh
if [ "$1" = kind ]; then
  echo managed
else
  echo "Ardia is managed by Nix. Update it with scripts/deps update ardia in dots." >&2
  exit 1
fi
