#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
bash "$REPO/scripts/lib/ensure-core.sh" ext
mkdir -p "$REPO/.local"
dir=$(mktemp -d "$REPO/.local/session-boundary.XXXXXX")
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$dir/project" --layered
cp "$REPO/tests/session_boundary_test.gd" "$dir/project/"
editor="$(cd "$REPO" && mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
export XDG_DATA_HOME="$dir/data"
unset DISPLAY WAYLAND_DISPLAY
timeout 45 "$editor" --headless --path "$dir/project" --import >"$dir/import.log" 2>&1
if grep -E "^(SCRIPT ERROR:|ERROR:)" "$dir/import.log"; then exit 1; fi
python3 "$REPO/tests/session_boundary.py" "$editor" "$dir" 2>&1 | tee "$dir/result.log"
grep -Eq '^Session boundary: [1-9][0-9]* passed, 0 failed' "$dir/result.log"
! grep -Eq '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/result.log"
