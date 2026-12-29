#!/usr/bin/env bash
# Test engine/patches with a small Linux build of the same source, in a private headless compositor on a software driver.
#
#   usage: engine/test-engine.sh [OUTPUT_DIR]
#
# Environment: COUCHCLIENT_ENGINE_CACHE and COUCHCLIENT_ENGINE_JOBS as for build-android-template.sh,
# COUCHCLIENT_ENGINE_HARDWARE=1 to test on this machine's own OpenGL ES driver.
set -euo pipefail
ulimit -c 0
ENGINE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(dirname "$ENGINE")"
CACHE="${COUCHCLIENT_ENGINE_CACHE:-$HOME/.cache/godot-couch-client/engine}"
JOBS="${COUCHCLIENT_ENGINE_JOBS:-6}"
OUT="${1:-$REPO/build/engine-test}"
if [[ "${COUCHCLIENT_ENGINE_WRAPPED:-}" != 1 && "${CI:-}" != true ]]; then
  COUCHCLIENT_ENGINE_WRAPPED=1 exec "$REPO/scripts/heavy.sh" engine-test --cpu "$JOBS" --mem 6G -- "${BASH_SOURCE[0]}" "$OUT"
fi
source "$REPO/scripts/lib/paths.sh"
source "$ENGINE/lib/source.sh"
mapfile -t patches < <(find "$ENGINE/patches" -maxdepth 1 -name '*.patch' | LC_ALL=C sort)
mkdir -p "$CACHE"
exec 9> "$CACHE/tree-linux.lock"
flock 9
prepare_engine_tree tree-linux "${patches[@]}"
prepare_scons
# Only what the test project needs: 2D, GDScript, text and OpenGL ES.
(cd "$CACHE/tree-linux" && BUILD_NAME=couch "${SCONS[@]}" platform=linuxbsd target=template_debug arch=x86_64 \
  modules_enabled_by_default=no module_gdscript_enabled=yes module_freetype_enabled=yes module_text_server_fb_enabled=yes \
  vulkan=no accesskit=no wayland=no optimize=speed warnings=no progress=no -j"$JOBS") >&2
rm -rf "$OUT"; mkdir -p "$OUT"
driver=(LIBGL_ALWAYS_SOFTWARE=1 __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json MESA_SHADER_CACHE_DISABLE=1)
[[ "${COUCHCLIENT_ENGINE_HARDWARE:-}" != 1 ]] || driver=()
source "$RS/scripts/lib/gamescope.sh"
gs_start 640 360 "$OUT"
trap 'gs_teardown "$OUT"' EXIT
env -u WAYLAND_DISPLAY DISPLAY="$GS_DISPLAY" "${driver[@]}" \
  python3 "$ENGINE/tests/run-background-shaders.py" "$CACHE"/tree-linux/bin/godot.linuxbsd.template_debug.x86_64 "$OUT"
