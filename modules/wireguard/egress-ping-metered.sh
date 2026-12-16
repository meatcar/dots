#!/bin/sh
set -eu
: "${stock:?}" "${out:?}"

# Keep the upstream thresholds, delays and averaging windows for both groups.
# Fail the build if a new template format would leave a rule unscoped.
awk '
  /^[[:space:]]*template:/ {
    if ($2 !~ /^ping_/) exit 1
    templates++
    if (vpn) sub(/ping_/, "wg0_ping_")
    print
    print "chart labels: _collect_job=" (vpn ? "wg0_egress" : "!wg0_egress *")
    next
  }
  /^ *chart labels:/ { exit 1 }
  vpn && /^ *(warn|crit):/ {
    sub(/: */, ": $connectivity.link.metered != 1 AND (")
    $0 = $0 ")"
    gated++
  }
  { print }
  END { if (!templates || gated < templates / 2) exit 1 }
' "$stock" vpn=1 "$stock" >"$out"
