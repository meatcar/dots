# shellcheck shell=sh
# Resolve local AI coding agent attribution trailers from environment variables.
# Sourced by git prepare-commit-msg hook and jj wrapper (zero subshells in human shells).
#
# Sets:
#   AGENT_KIND       - amp | pi | codex | claude | antigravity | ""
#   AGENT_CO_AUTHOR  - "Name <email>" or ""
#   AGENT_SESSION    - sanitized native session/conversation ID or ""
#   AGENT_AMP_THREAD - "https://ampcode.com/threads/T-..." (Amp only) or ""

_agent_trailers_sanitize() {
  # Strip ASCII control characters (including CR/LF/TAB) so trailer values stay single-line.
  printf '%s' "$1" | "${_AGENT_TRAILERS_TR:-tr}" -d '\000-\037\177'
}

_agent_trailers_truthy() {
  case "${1:-}" in
  "" | 0 | false | FALSE | no | NO) return 1 ;;
  *) return 0 ;;
  esac
}

# shellcheck disable=SC2034
resolve_agent_trailers() {
  AGENT_KIND=""
  AGENT_CO_AUTHOR=""
  AGENT_SESSION=""
  AGENT_AMP_THREAD=""

  # Escape hatch: NO_AGENT_TRAILERS=1 (or any truthy value) disables attribution.
  if _agent_trailers_truthy "${NO_AGENT_TRAILERS:-}"; then
    return 0
  fi

  # Fast path for human shells: zero external processes when no agent env var is set.
  if [ -z "${AMP_CURRENT_THREAD_ID:-}${AMP_THREAD_ID:-}${PI_SESSION_ID:-}${CODEX_THREAD_ID:-}${CODEX_SESSION_ID:-}${CODEX_CI:-}${CODEX_SANDBOX:-}${CLAUDECODE:-}${ANTIGRAVITY_AGENT:-}${ANTIGRAVITY_CONVERSATION_ID:-}" ]; then
    return 0
  fi

  if [ -n "${AMP_CURRENT_THREAD_ID:-}" ] || [ -n "${AMP_THREAD_ID:-}" ]; then
    AGENT_KIND="amp"
    if ! _agent_trailers_truthy "${AMP_DISABLE_AMP_COAUTHOR_TRAILER:-}"; then
      AGENT_CO_AUTHOR="Amp <amp@ampcode.com>"
    fi
    _raw_id=${AMP_CURRENT_THREAD_ID:-${AMP_THREAD_ID:-}}
    _clean_id=$(_agent_trailers_sanitize "$_raw_id")
    AGENT_SESSION=$_clean_id
    if ! _agent_trailers_truthy "${AMP_DISABLE_AMP_THREAD_TRAILER:-}"; then
      case "$_clean_id" in
      T-*)
        AGENT_AMP_THREAD="https://ampcode.com/threads/$_clean_id"
        ;;
      https://ampcode.com/threads/T-*)
        AGENT_AMP_THREAD=$_clean_id
        ;;
      esac
    fi
  elif [ -n "${PI_SESSION_ID:-}" ]; then
    AGENT_KIND="pi"
    AGENT_CO_AUTHOR="Pi <noreply@pi.dev>"
    AGENT_SESSION=$(_agent_trailers_sanitize "$PI_SESSION_ID")
  elif [ -n "${CODEX_THREAD_ID:-}" ] || [ -n "${CODEX_SESSION_ID:-}" ] || _agent_trailers_truthy "${CODEX_CI:-}" || _agent_trailers_truthy "${CODEX_SANDBOX:-}"; then
    AGENT_KIND="codex"
    AGENT_CO_AUTHOR="Codex <noreply@openai.com>"
    _raw_id=${CODEX_THREAD_ID:-${CODEX_SESSION_ID:-}}
    if [ -n "$_raw_id" ]; then
      AGENT_SESSION=$(_agent_trailers_sanitize "$_raw_id")
    fi
  elif _agent_trailers_truthy "${CLAUDECODE:-}"; then
    AGENT_KIND="claude"
    AGENT_CO_AUTHOR="Claude <noreply@anthropic.com>"
    if [ -n "${CLAUDE_SESSION_ID:-}" ]; then
      AGENT_SESSION=$(_agent_trailers_sanitize "$CLAUDE_SESSION_ID")
    fi
  elif _agent_trailers_truthy "${ANTIGRAVITY_AGENT:-}" || [ -n "${ANTIGRAVITY_CONVERSATION_ID:-}" ]; then
    AGENT_KIND="antigravity"
    AGENT_CO_AUTHOR="Antigravity <200291788+gemini-code-assist@users.noreply.github.com>"
    if [ -n "${ANTIGRAVITY_CONVERSATION_ID:-}" ]; then
      AGENT_SESSION=$(_agent_trailers_sanitize "$ANTIGRAVITY_CONVERSATION_ID")
    fi
  fi
}
