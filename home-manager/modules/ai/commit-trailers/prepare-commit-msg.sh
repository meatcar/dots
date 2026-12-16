#!/bin/sh
set -eu

msg_file=${1:-}
commit_source=${2:-}

# Only inject on -m / -F commits.
# Skip interactive templates ("template" / ""), merges, squashes, and --amend --no-edit ("commit").
[ -n "$msg_file" ] || exit 0
[ "$commit_source" = "message" ] || exit 0

_AGENT_TRAILERS_TR="@tr@"
# shellcheck disable=SC1091
. "@resolve_lib@"

resolve_agent_trailers

# Human shell, NO_AGENT_TRAILERS=1, or Amp (Amp injects its own git trailers natively).
[ -n "$AGENT_KIND" ] || exit 0
[ "$AGENT_KIND" = "amp" ] && exit 0
[ -n "$AGENT_CO_AUTHOR" ] || exit 0

# Skip replay operations so an agent isn't stamped onto commits it only cherry-picks/rebases/reverts.
git_dir=$(git rev-parse --git-dir 2>/dev/null) || exit 0
if [ -f "$git_dir/CHERRY_PICK_HEAD" ] ||
  [ -f "$git_dir/REVERT_HEAD" ] ||
  [ -d "$git_dir/rebase-merge" ] ||
  [ -d "$git_dir/rebase-apply" ]; then
  exit 0
fi

# Never turn an empty or comment-only commit message into a trailer-only commit.
stripped=$(git stripspace --strip-comments <"$msg_file")
[ -n "$stripped" ] || exit 0

# A clean revert passes "message" without REVERT_HEAD. Git leaves the
# generated message in MERGE_MSG, even for localized or --reference reverts.
if [ -f "$git_dir/MERGE_MSG" ] &&
  [ "$stripped" = "$(git stripspace --strip-comments <"$git_dir/MERGE_MSG")" ]; then
  exit 0
fi

# Skip autosquash commits (--fixup / --squash / --amend-fixup pass $2=message).
case "$stripped" in
"fixup! "* | "squash! "* | "amend! "*) exit 0 ;;
esac

# If Amp already stamped Amp-Thread-ID (e.g. outer agent env leaked into Amp), leave untouched.
if git interpret-trailers --parse <"$msg_file" | "@grep@" -iq '^Amp-Thread-ID:'; then
  exit 0
fi

set -- --in-place --where end --if-exists doNothing --if-missing add \
  --trailer "Co-authored-by: $AGENT_CO_AUTHOR"
if [ -n "$AGENT_SESSION" ]; then
  set -- "$@" --trailer "Agent-Session: $AGENT_SESSION"
fi

git interpret-trailers "$@" "$msg_file"
