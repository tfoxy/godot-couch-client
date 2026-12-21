#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
if [[ ! -f "$REPO/shell/core_ext/build/libcouch_core_ext.so" ]]; then
  "$REPO/scripts/build-core-ext.sh"
fi
mkdir -p "$REPO/.local"
scratch="$(mktemp -d "$REPO/.local/trust.XXXXXX")"
echo "Trust logs: $scratch"
project="$scratch/project"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$project" --legacy
cp "$REPO/tests/"{trust_store_test,approve_publisher_layout_test}.gd "$project/"
editor="$(cd "$REPO" && mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
export XDG_DATA_HOME="$scratch/user-data"
unset DISPLAY WAYLAND_DISPLAY
run() {
  local log="$1"
  shift
  timeout 60 "$editor" --headless --path "$project" "$@" 2>&1 | tee "$scratch/$log.log"
  ! grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$scratch/$log.log"
}
run import --import
run parse-shell --check-only -s res://shell.gd
run parse-store-test --check-only -s res://trust_store_test.gd
run store-test -s res://trust_store_test.gd -- "--trust-fingerprint=$(printf '%064d' 3)"
[[ "$(grep -Fxc '[shell] ignoring corrupt user://trust.json' "$scratch/store-test.log")" == 2 ]]
run parse-layout-test --check-only -s res://approve_publisher_layout_test.gd
run layout-test -s res://approve_publisher_layout_test.gd
