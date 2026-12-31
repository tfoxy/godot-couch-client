#!/usr/bin/env bash
# Run after test-web.sh, with Scenewire's capture and host template installed.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
if [[ ${MOTION_ADMITTED:-} != 1 ]]; then
  MOTION_ADMITTED=1 exec "$REPO/scripts/heavy.sh" small-groups --cpu 2 --mem 2500M -- "$REPO/scripts/test-web-motion.sh"
fi
cd "$REPO"
mkdir -p .local
out="$(mktemp -d "$REPO/.local/web-motion.XXXXXX")"
trap 'rm -rf "$out"' EXIT
cp "$RS/fixtures/static-background/"{loader.gd,project.godot,background.tscn} "$out/"
cp tests/web_motion.gd "$out/background.gd"
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET
editor="$("$REPO/scripts/lib/godot-editor.sh")"
XDG_DATA_HOME="$out/data" "$editor" --headless --path "$out" --import
XDG_DATA_HOME="$out/data" "$editor" --headless --path "$out" --check-only --script res://background.gd
mise exec -- node web/tests/web-motion.mjs "$out" "$RS"
