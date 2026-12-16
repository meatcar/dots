#!/bin/sh
set -eu

BUNDLE='@bundle@'
PATCHER='@patcher@'
REMOTE_INSTALL='@remoteInstall@'
NODE='@node@'
VERSION='@version@'

usage() {
  cat <<'EOF'
usage: t3-sync-amp-acp [options] [--local | <ssh-target>...]

Install the pinned amp-acp bundle and configure T3 Code's Amp provider
(acpRegistry_amp) to run it via config.commandPath.

Options:
  --local             Configure this machine's T3 userdata instead of SSH targets
  --t3-dir <dir>      T3 userdata directory (default: $HOME/.t3/userdata)
  --command <path>    Explicit value for acpRegistry_amp.config.commandPath
                      (default: resolved non-shim amp-acp on PATH, else $HOME/.local/bin/amp-acp)
  --if-configured     Only update settings.json if it already defines acpRegistry_amp
  --no-create         Alias for --if-configured
  --revert            Remove config.commandPath so T3 uses the ACP registry again
  -h, --help          Show this help
EOF
}

local_mode=0
t3_dir=""
command_path=""
if_configured=0
revert=0

while [ $# -gt 0 ]; do
  case "$1" in
  --local)
    local_mode=1
    ;;
  --t3-dir)
    [ $# -ge 2 ] || {
      echo "t3-sync-amp-acp: --t3-dir requires a value" >&2
      exit 2
    }
    t3_dir=$2
    shift
    ;;
  --command)
    [ $# -ge 2 ] || {
      echo "t3-sync-amp-acp: --command requires a value" >&2
      exit 2
    }
    command_path=$2
    shift
    ;;
  --if-configured | --no-create)
    if_configured=1
    ;;
  --revert)
    revert=1
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  --)
    shift
    break
    ;;
  -*)
    echo "t3-sync-amp-acp: unknown option: $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    break
    ;;
  esac
  shift
done

if [ "$local_mode" -eq 1 ] && [ $# -gt 0 ]; then
  echo "t3-sync-amp-acp: cannot combine --local with SSH targets" >&2
  exit 2
fi

if [ "$local_mode" -eq 0 ] && [ $# -eq 0 ]; then
  usage >&2
  exit 2
fi

is_local_shim() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
    *'.local/lib/amp-acp/index.js'*) return 0 ;;
    esac
  done <"$1"
  return 1
}

find_non_shim_amp_acp() {
  rest="${PATH:-}:"
  while [ -n "$rest" ]; do
    dir=${rest%%:*}
    rest=${rest#*:}
    [ -n "$dir" ] || dir=.
    candidate="$dir/amp-acp"
    if [ -f "$candidate" ] && [ -x "$candidate" ] && ! is_local_shim "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

run_local() {
  target_t3_dir=${t3_dir:-"$HOME/.t3/userdata"}
  settings_path="$target_t3_dir/settings.json"
  set -- --settings "$settings_path"
  if [ "$revert" -eq 1 ]; then
    set -- "$@" --revert
  elif [ -n "$command_path" ]; then
    set -- "$@" --command-path "$command_path"
  elif resolved=$(find_non_shim_amp_acp); then
    set -- "$@" --command-path "$resolved"
  else
    set -- "$@" --bundle "$BUNDLE"
  fi
  if [ "$if_configured" -eq 1 ]; then
    set -- "$@" --if-configured
  fi

  "$NODE" "$PATCHER" "$@"

  if [ "$revert" -eq 0 ] && [ -x "$HOME/.amp/bin/amp" ]; then
    echo "note: stale $HOME/.amp/bin/amp exists; amp-acp SDK fallback prefers it over PATH" >&2
  fi
}

sync_remote() {
  target=$1
  echo "[$target] syncing amp-acp $VERSION ..."

  payload_dir=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$payload_dir'" EXIT
  if [ "$revert" -eq 0 ] && [ -z "$command_path" ]; then
    cp "$BUNDLE" "$payload_dir/index.js"
  fi
  cp "${PATCHER%/*}/amp-acp.sh" "$payload_dir/amp-acp.sh"
  cp "$PATCHER" "$payload_dir/patch-t3-settings.mjs"
  cp "$REMOTE_INSTALL" "$payload_dir/remote-install.sh"

  "$NODE" -e '
    const fs = require("node:fs");
    const [out, t3Dir, commandPath, ifConfigured, revert] = process.argv.slice(1);
    fs.writeFileSync(out, JSON.stringify({
      t3Dir: t3Dir || "",
      commandPath: commandPath || "",
      ifConfigured: ifConfigured === "1",
      revert: revert === "1",
    }));
  ' "$payload_dir/options.json" "$t3_dir" "$command_path" "$if_configured" "$revert"

  if [ "$revert" -eq 1 ]; then
    : >"$payload_dir/revert"
  fi

  # Compatible with POSIX sh, bash, zsh, and fish as the remote login shell.
  # shellcheck disable=SC2016
  remote_cmd='sh -u -c '\''d=$(mktemp -d) || exit 1; if tar -C "$d" -xf - && sh "$d/remote-install.sh" "$d"; then rc=0; else rc=$?; fi; rm -rf "$d"; exit $rc'\'''
  # shellcheck disable=SC2029
  tar -C "$payload_dir" -cf - . |
    ssh "$target" "$remote_cmd"

  rm -rf "$payload_dir"
  trap - EXIT
}

if [ "$local_mode" -eq 1 ]; then
  run_local
  exit 0
fi

for target in "$@"; do
  sync_remote "$target"
done
