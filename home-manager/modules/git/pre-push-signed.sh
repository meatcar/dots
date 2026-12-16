#!/bin/sh
# Refuse to push own unsigned commits.
# Own: committer email is a principal in gpg.ssh.allowedSignersFile.

signers=$(git config --path gpg.ssh.allowedSignersFile) || exit 0
[ -r "$signers" ] || exit 0

set --
while read -r principals _; do
  case $principals in '' | '#'*) continue ;; esac
  old_ifs=$IFS
  IFS=,
  for email in $principals; do
    set -- "$@" "--committer=<$email>"
  done
  IFS=$old_ifs
done <"$signers"
[ "$#" -gt 0 ] || exit 0

unsigned=$(
  while read -r _ local_oid _ _; do
    case $local_oid in *[!0]*) ;; *) continue ;; esac
    git log --fixed-strings "$@" --format='%G? %h %s' "$local_oid" --not --remotes
  done | sed -n 's/^N //p' | sort -u
)
[ -z "$unsigned" ] && exit 0

cat >&2 <<EOF
pre-push: refusing to push unsigned commits:
$(printf '%s\n' "$unsigned" | sed 's/^/  /')

Sign them, then push again:
  jj repo:  jj git push (signs on push)
  git repo: git rebase --force-rebase --gpg-sign <base>
Do not bypass with --no-verify.
EOF
exit 1
