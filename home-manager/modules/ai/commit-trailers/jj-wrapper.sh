#!/bin/sh
set -eu

# Bypass injection during dynamic shell completion.
if [ -n "${COMPLETE:-}" ]; then
  exec "@real_jj@" "$@"
fi

_AGENT_TRAILERS_TR="@tr@"
# shellcheck disable=SC1091
. "@resolve_lib@"

resolve_agent_trailers

# Human shell or NO_AGENT_TRAILERS=1: zero-fork exec.
if [ -z "$AGENT_KIND" ]; then
  exec "@real_jj@" "$@"
fi

toml_quote() {
  printf '"%s"' "$(printf '%s' "$1" | "@sed@" 's/\\/\\\\/g; s/"/\\"/g')"
}

_co_author_arg=""
_session_arg=""
_amp_thread_arg=""

if [ -n "$AGENT_CO_AUTHOR" ]; then
  _co_author_arg="agent.co_author=$(toml_quote "$AGENT_CO_AUTHOR")"
fi

if [ "$AGENT_KIND" = "amp" ]; then
  if [ -n "$AGENT_AMP_THREAD" ]; then
    _amp_thread_arg="agent.amp_thread=$(toml_quote "$AGENT_AMP_THREAD")"
  fi
else
  if [ -n "$AGENT_SESSION" ]; then
    _session_arg="agent.session=$(toml_quote "$AGENT_SESSION")"
  fi
fi

if [ -n "$_amp_thread_arg" ]; then
  set -- --config "$_amp_thread_arg" "$@"
fi
if [ -n "$_session_arg" ]; then
  set -- --config "$_session_arg" "$@"
fi
if [ -n "$_co_author_arg" ]; then
  set -- --config "$_co_author_arg" "$@"
fi

exec "@real_jj@" "$@"
