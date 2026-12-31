#!/usr/bin/env bash
# Exercise the release AppImage inside the private compositor only.
set -euo pipefail
ulimit -c 0
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET COUCHCOOP_SESSION_HOST_BIND
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
if [[ ${LINUX_RENDER_ADMITTED:-} != 1 ]]; then
  LINUX_RENDER_ADMITTED=1 exec "$REPO/scripts/heavy.sh" linux-render -- "$REPO/scripts/check-linux-shell.sh"
fi
image="$REPO/build/linux/godot-couch-x86_64.AppImage"
[[ -x "$image" ]] || { echo "Run scripts/build-linux-shell.sh first." >&2; exit 1; }
out="$REPO/artifacts/linux"
mkdir -p "$out" "$REPO/.local"
scratch="$(mktemp -d "$REPO/.local/linux-render.XXXXXX")"
export XDG_DATA_HOME="$scratch/data" COUCHCOOP_SESSION_B=0 RS_DISPLAY_MODE=gamescope
source "$RS/scripts/lib/gamescope.sh"
trap 'gs_teardown "$scratch/display"; rm -rf "$scratch"' EXIT
host="${SESSION_HOST_PROJECT:-$SCENEWIRE/../sts2-couch-coop/tests/CouchCoop.Mod.Tests}"
fixture="${SESSION_HOST_DLL:-$host/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll}"
rm -f "$out"/{hosts-vulkan,hosts-opengl,joined}.png "$out"/{vulkan,opengl,host}.log
gs_start 1280 800 "$scratch/display"
gs_require_live
python3 "$REPO/tests/linux_render.py" "$image" "$scratch" "$out" "${SESSION_CAPTURE_ROOT:-$RS}" "$fixture"
