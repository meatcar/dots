#!/bin/sh
# Pause zswap's shrinker across hibernation and drop clean page cache
# beforehand so hibernation preallocation does not starve kswapd0 down to
# 0 kB free RAM.
set -eu

phase=${1:-}
# During suspend-then-hibernate, $2 stays the same across both phases.
# SYSTEMD_SLEEP_ACTION identifies the current operation, including fallback.
action=${SYSTEMD_SLEEP_ACTION:-${2:-}}
case "$action" in
hibernate | hybrid-sleep) ;;
*) exit 0 ;;
esac

shrinker=/sys/module/zswap/parameters/shrinker_enabled
state=/run/hibernate-prep-zswap-shrinker

case "$phase" in
pre)
  if [ -w "$shrinker" ] && [ "$(cat "$shrinker")" = Y ]; then
    printf 'N\n' >"$shrinker"
    : >"$state"
  fi
  sync
  if [ -w /proc/sys/vm/drop_caches ]; then
    printf '3\n' >/proc/sys/vm/drop_caches
  fi
  ;;
post)
  if [ -f "$state" ]; then
    rm -f "$state"
    if [ -w "$shrinker" ]; then
      printf 'Y\n' >"$shrinker"
    fi
  fi
  ;;
esac
