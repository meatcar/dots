#!/bin/sh
# Enable Insta360 Link 2 AI tracking. Retries briefly while the USB UVC
# extension unit settles after attach or resume; exits 0 when undocked.
set -eu

dev="${1:-/dev/v4l/by-id/usb-Insta360_Insta360_Link_2-video-index0}"

attempt=1
max_attempts=5
last_out=""

while [ "$attempt" -le "$max_attempts" ]; do
  if [ ! -e "$dev" ]; then
    exit 0
  fi
  if last_out=$(insta360 -d "$dev" tracking on 2>&1); then
    if printf '%s\n' "$last_out" | grep -qx 'OK'; then
      exit 0
    fi
  fi
  if [ "$attempt" -lt "$max_attempts" ]; then
    sleep 1
  fi
  attempt=$((attempt + 1))
done

echo "insta360-link2-tracking: failed to enable AI tracking on $dev after $max_attempts attempts: $last_out" >&2
exit 1
