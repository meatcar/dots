#!/bin/sh
set -eu

# ExecStopPost receives SERVICE_RESULT even if ExecStart failed. The directory
# is on tmpfs and readable by Netdata, which cannot access the user bus.
marker=/run/netdata-user-units/$1
if [ "${SERVICE_RESULT:-success}" = success ]; then
  rm -f "$marker"
else
  touch "$marker"
fi
