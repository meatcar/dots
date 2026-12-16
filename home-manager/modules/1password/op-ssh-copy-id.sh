#!/bin/sh
set -eu

usage() {
  cat <<'EOF'
Usage: op-ssh-copy-id [-t TYPE] DESTINATION

Give DESTINATION its own SSH key, kept in 1Password:
  1. generate a key in the Private vault, bookmarked to ssh://DESTINATION
  2. install it on DESTINATION, signing in with the key it accepts today
  3. check that DESTINATION accepts the new key
  4. if the old key has a bookmark for DESTINATION, open the old key in
     1Password and wait while you remove that bookmark; notify once the old
     key has no bookmarks left

DESTINATION is what you type after `ssh`: host, user@host, or a Host alias.
Ports and other options belong in ~/.ssh/config, since the bookmark only
records DESTINATION.

  -t TYPE  rsa4096 (default), rsa3072, rsa2048, or ed25519
EOF
}

die() {
  printf 'op-ssh-copy-id: %s\n' "$1" >&2
  exit 1
}

type=rsa4096
while getopts t:h opt; do
  case $opt in
  t) type=$OPTARG ;;
  h)
    usage
    exit 0
    ;;
  *) die "unknown option; see -h" ;;
  esac
done
shift $((OPTIND - 1))
[ $# -eq 1 ] || die "expected one DESTINATION; see -h"
dest=$1
case $type in rsa4096 | rsa3072 | rsa2048 | ed25519) ;; *) die "unknown key type '$type'; see -h" ;; esac
case $dest in -* | *[[:space:]]* | *:*) die "DESTINATION must be host, user@host, or a Host alias" ;; esac

case $dest in
*@*)
  user=${dest%@*}
  host=${dest##*@}
  ;;
*)
  user=
  host=$dest
  ;;
esac
bookmarks_config=$HOME/.ssh/1Password/config
op_agent=$HOME/.1password/agent.sock

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Print the fingerprint of the first of the public key files given that
# DESTINATION accepts. The server answers before any signature, so this never
# prompts 1Password. One connection for all keys: sshd penalizes each
# connection that fails to authenticate (PerSourcePenalties).
accepted() {
  n=$#
  while [ "$n" -gt 0 ]; do
    set -- "$@" -i "$1"
    shift
    n=$((n - 1))
  done
  log=$(timeout 60 ssh -v -o BatchMode=yes -o ControlPath=none -o ControlMaster=no \
    -o IdentityAgent=none -o IdentitiesOnly=yes -o IdentityFile=none "$@" \
    -o PreferredAuthentications=publickey -o ConnectTimeout=15 \
    "$dest" exit </dev/null 2>&1) || true
  printf '%s\n' "$log" | sed -n 's/.*Server accepts key: .* \(SHA256:[^ ]*\).*/\1/p' | sed -n 1p
}

fingerprint() { ssh-keygen -lf "$1" | cut -d' ' -f2; }

# Print the Match lines of bookmarks whose key file holds the public key in $1.
bookmarks() {
  [ -f "$bookmarks_config" ] || return 0
  want=$(cut -d' ' -f1,2 "$1")
  awk '/^Match /{m=$0} /^[[:space:]]*IdentityFile /{print $2 "\t" m}' "$bookmarks_config" |
    while IFS="$(printf '\t')" read -r file match; do
      case $file in \~/*) file=$HOME/${file#\~/} ;; esac
      if [ "$(cut -d' ' -f1,2 "$file" 2>/dev/null)" = "$want" ]; then
        printf '%s\n' "$match"
      fi
    done
}

# Succeed if the key in $1 has a bookmark for DESTINATION.
bookmarked_here() {
  bookmarks "$1" >"$tmp/marks"
  while read -r match; do
    case " $match " in *" Host $host "*) ;; *) continue ;; esac
    if [ -n "$user" ]; then
      case " $match " in *" User $user "*) return 0 ;; esac
    else
      case " $match " in *" User "*) ;; *) return 0 ;; esac
    fi
  done <"$tmp/marks"
  return 1
}

echo "Finding the key $dest accepts today…"
old=
old_title=
SSH_AUTH_SOCK=$op_agent ssh-add -L >"$tmp/agent" || die "1Password's SSH agent at $op_agent lists no keys; is 1Password unlocked?"
n=0
while read -r key_type key_data key_title; do
  n=$((n + 1))
  printf '%s %s\n' "$key_type" "$key_data" >"$tmp/key$n.pub"
  printf '%s\n' "$key_title" >"$tmp/key$n.title"
done <"$tmp/agent"
match=$(accepted "$tmp"/key*.pub)
for key in "$tmp"/key*.pub; do
  if [ -n "$match" ] && [ "$(fingerprint "$key")" = "$match" ]; then
    old=$key
    old_title=$(cat "${key%.pub}.title")
  fi
done
if [ -n "$old" ]; then
  echo "  $dest accepts \"$old_title\"."
else
  echo "  $dest accepts no 1Password key; ssh-copy-id will ask for a password."
fi

echo "Generating a $type key in 1Password…"
created=$(op item create --category ssh --ssh-generate-key "$type" --vault Private \
  --title "$dest" "bookmark[url]=ssh://$dest" --format json |
  jq -r '.id, (.fields[] | select(.id == "public_key") | .value)') ||
  die "1Password did not create the key"
new_id=$(printf '%s\n' "$created" | sed -n 1p)
printf '%s %s\n' "$(printf '%s\n' "$created" | sed -n 2p)" "$dest (1Password)" >"$tmp/new.pub"
if [ -z "$new_id" ] || ! ssh-keygen -lf "$tmp/new.pub" >/dev/null; then
  die "1Password created no usable key"
fi
undo="Delete the new key with: op item delete $new_id"

echo "Installing it on $dest…"
if [ -n "$old" ]; then
  # Offer only the old key: the new key's bookmark already pins DESTINATION to it.
  ssh-copy-id -f -i "$tmp/new.pub" -o IdentitiesOnly=yes -o "IdentityFile=$old" "$dest" ||
    die "ssh-copy-id failed. $undo"
else
  ssh-copy-id -f -i "$tmp/new.pub" "$dest" || die "ssh-copy-id failed. $undo"
fi

[ "$(accepted "$tmp/new.pub")" = "$(fingerprint "$tmp/new.pub")" ] ||
  die "$dest does not accept the new key. $undo"
echo "  $dest accepts the new key \"$dest\"."

if [ -z "$old" ] || ! bookmarked_here "$old"; then
  exit 0
fi

old_ids=$(op item list --categories "SSH Key" --vault Private --format json |
  jq -r --arg title "$old_title" '.[] | select(.title == $title) | "\(.id) \(.vault.id)"') ||
  old_ids=
link=
while read -r id vault; do
  [ -n "$id" ] || continue
  if [ "$(op item get "$id" --fields 'label=public key' </dev/null | cut -d' ' -f1,2)" = "$(cut -d' ' -f1,2 "$old")" ]; then
    account=$(op whoami --format json </dev/null | jq -r '"a=\(.account_uuid)&h=\(.url | sub("^https://"; ""))"') &&
      link="https://start.1password.com/open/i?$account&v=$vault&i=$id"
    break
  fi
done <<EOF
$old_ids
EOF

echo
echo "Remove the ssh://$dest bookmark from \"$old_title\" in 1Password:"
echo "  ${link:-search 1Password for \"$old_title\"}"
[ -z "$link" ] || xdg-open "$link" >/dev/null 2>&1 || true
echo "Waiting for the bookmark to go (Ctrl-C to stop waiting)…"
while bookmarked_here "$old"; do sleep 2; done

left=$(wc -l <"$tmp/marks")
if [ "$left" -eq 0 ]; then
  message="\"$old_title\" has no SSH bookmarks left. Once no host uses it, remove it from authorized_keys and archive it."
  echo "$message"
  notify-send --app-name=1Password "SSH key has no bookmarks" "$message" || true
else
  echo "\"$old_title\" still has $left bookmark(s)."
fi
