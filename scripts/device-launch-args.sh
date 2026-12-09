#!/usr/bin/env bash
# Add Godot's user arguments to the activity launch owned by the phone runner.
set -euo pipefail
if [[ $# -eq 6 && "$1 $2 $3 $4 $5" == "shell am start -W -n" ]]; then
  set -- "$@" --esa command_line_params "--,--connect=${COUCHCLIENT_DEVICE_ORIGIN:?missing server origin}"
fi
exec "${COUCHCLIENT_DEVICE_ADB:?missing device transport}" "$@"
