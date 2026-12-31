#!/usr/bin/env bash
# Pass the capture directory from Scenewire's render-stream/scripts/test/run-static-particles.sh.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
if [[ $# != 1 || ! -s "$1/recording-patch.rs2" || ! -d "$1/store" ]]; then
  echo "usage: $0 <static-particles capture directory>" >&2
  exit 2
fi
if [[ ${MOTION_ADMITTED:-} != 1 ]]; then
  MOTION_ADMITTED=1 exec "$REPO/scripts/heavy.sh" small-groups --cpu 2 --mem 2500M -- "$REPO/scripts/test-session-motion.sh" "$@"
fi
capture="$(realpath "$1")"
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET
bash "$REPO/scripts/lib/ensure-core.sh" ext
require_adapter librs_core_ext.so build-rs-core-ext.sh
editor="$("$REPO/scripts/lib/godot-editor.sh")"
mkdir -p "$REPO/.local"
out="$(mktemp -d "$REPO/.local/session-motion.XXXXXX")"
echo "Session motion evidence: $out"
project="$out/project"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$project" --layered
cp "$REPO/tests/session_motion_test.gd" "$project/"
mkdir -p "$project/ext/build"
cp "$RS/receiver/ext/"{.gdignore,rs_core.gdextension} "$project/ext/"
cp "$RS/receiver/ext/build/librs_core_ext.so" "$project/ext/build/"
export XDG_DATA_HOME="$out/data"
timeout 45 "$editor" --headless --path "$project" --import >"$out/import.log" 2>&1
timeout 40 "$editor" --headless --path "$project" --check-only --script res://session_motion_test.gd >"$out/check.log" 2>&1
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$out/"{import,check}.log; then exit 1; fi

RS_DISPLAY_MODE=gamescope
source "$RS/scripts/lib/gamescope.sh"
trap 'gs_teardown' EXIT
render() {
  local size="$1" log="$out/$1.log"
  shift
  gs_start "${size%x*}" "${size#*x}" "$out/display-$size"
  GS_GODOT_ENV=("WAYLAND_SOCKET=-1")
  gs_launch_godot "$GS_DISPLAY" "$editor" "$project" "$log" --resolution "$size" \
    --rendering-method mobile --rendering-driver vulkan --max-fps 60 --quit-after 1800 \
    --script res://session_motion_test.gd -- "$out" "$@"
  wait "$GS_LAST_GODOT_PID" || { cat "$log"; return 1; }
  gs_teardown
  cat "$log"
  grep -Eq '^Session motion: [1-9][0-9]* passed, 0 failed$' "$log"
  # The private compositor has no X11 input method.
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$log" | \
      grep -Ev "^WARNING: Failed to create wd[.]xic as the input method or its xim server may not have started yet[.]$"; then return 1; fi
}
for size in 1280x720 2400x1080 1080x2400; do
  render "$size"
  test -s "$out/performance-$size.png"
done
render 640x360 "$capture"
