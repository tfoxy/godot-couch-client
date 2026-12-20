#!/usr/bin/env bash
# Exercise the standalone settings validators and the settings screen without mounting a pack.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
case "${1:-}" in
  '') ;;
  --screenshots)
    if [[ "${COUCHCLIENT_SETTINGS_SCREEN_WRAPPED:-}" != 1 ]]; then
      COUCHCLIENT_SETTINGS_SCREEN_WRAPPED=1 exec "$repo/scripts/heavy.sh" settings-screenshots -- "$repo/scripts/test-settings-schema.sh" --screenshots
    fi
    ;;
  *) echo "usage: $0 [--screenshots]" >&2; exit 2 ;;
esac
library="$repo/shell/core_ext/build/libcouch_core_ext.so"
if [[ ! -f "$library" ]]; then
  "$repo/scripts/build-core-ext.sh"
fi
mkdir -p "$repo/.local"
scratch="$(mktemp -d "$repo/.local/settings-schema.XXXXXX")"
project="$scratch/project"
mkdir -p "$project"/{.godot,core_ext/build,shell/packs,shell/net,shell/storage,shell/ui,tests,docs/vectors,scripts}
sed '/^run\/main_scene=/d' "$repo/shell/project.godot" > "$project/project.godot"
cp "$repo/shell/core_ext/couch_core.gdextension" "$project/core_ext/"
cp "$library" "$project/core_ext/build/"
printf 'res://core_ext/couch_core.gdextension\n' > "$project/.godot/extension_list.cfg"
cp "$repo/shell/packs/settings_schema.gd" "$project/shell/packs/"
cp "$repo/shell/net/json_document.gd" "$project/shell/net/"
cp "$repo/shell/storage/"{atomic_file,pack_settings}.gd "$project/shell/storage/"
cp "$repo/shell/ui/"{pack_settings_screen.gd,pack_settings_screen.tscn,screen_layout.gd} "$project/shell/ui/"
cp "$repo/tests/"{settings_schema_test,pack_settings_screen_test}.gd "$project/tests/"
cp "$repo/docs/vectors/"{settings,settings-3}.json "$project/docs/vectors/"
cp "$repo/scripts/demo-pack-fields.json" "$project/scripts/"
editor="$(cd "$repo" && mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
echo "Settings schema logs: $scratch"
status=0
python3 "$repo/tests/test_settings_schema.py" | tee "$scratch/python.log" || status=1
for script in shell/packs/settings_schema.gd shell/storage/pack_settings.gd \
    shell/ui/screen_layout.gd shell/ui/pack_settings_screen.gd \
    tests/settings_schema_test.gd tests/pack_settings_screen_test.gd; do
  log="$scratch/$(basename "$script" .gd)-parse.log"
  env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$scratch/user-data" \
    timeout 60 "$editor" --headless --path "$project" --check-only -s "res://$script" > "$log" 2>&1 || { cat "$log"; exit 1; }
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$log"; then status=1; fi
done
env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$scratch/user-data" \
  timeout 60 "$editor" --headless --path "$project" -s res://tests/settings_schema_test.gd 2>&1 | tee "$scratch/gdscript.log" || status=1
env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$scratch/user-data" \
  timeout 60 "$editor" --headless --path "$project" -s res://tests/pack_settings_screen_test.gd 2>&1 | tee "$scratch/screen.log" || status=1
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$scratch/gdscript.log" "$scratch/screen.log"; then status=1; fi
# Both runners must report the same vectors and outcomes.
diff -u <(sed -nE 's/^(PASS|FAIL)  Python /\1  /p' "$scratch/python.log") \
  <(sed -nE 's/^(PASS|FAIL)  GDScript /\1  /p' "$scratch/gdscript.log") || status=1
[[ "$status" == 0 ]] || exit "$status"
[[ "${1:-}" == --screenshots ]] || exit 0

# Render the same harness with the shell's settings and a private headless compositor.
source "$repo/scripts/lib/paths.sh"
RS_DISPLAY_MODE=gamescope
source "$RS/scripts/lib/gamescope.sh"
out="$repo/artifacts/shell"
mkdir -p "$out"
cleanup() {
  if [[ -n "$GS_RUN_DIR" ]]; then gs_teardown "$GS_RUN_DIR"; fi
}
trap cleanup EXIT
capture() {
  local name="$1" width="$2" height="$3" display_dir="$scratch/display-$1"
  shift 3
  local shot="$scratch/settings-format3-$name.png"
  GS_GODOT_ENV=("XDG_DATA_HOME=$scratch/shot-user-data" "WAYLAND_SOCKET=-1")
  gs_start "$width" "$height" "$display_dir"
  gs_launch_godot "$GS_DISPLAY" "$editor" "$project" "$scratch/$name.log" \
    --rendering-method mobile --rendering-driver vulkan --resolution "${width}x${height}" \
    --max-fps 60 --quit-after 1800 --script res://tests/pack_settings_screen_test.gd -- "$shot" "$@"
  wait "$GS_LAST_GODOT_PID" || { cat "$scratch/$name.log"; return 1; }
  cat "$scratch/$name.log"
  # The private X11 display has no input-method server. Ignore its two expected warnings.
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$scratch/$name.log" | \
      grep -Ev "^WARNING: (XOpenIM failed|XCreateIC couldn't create wd[.]xic)$"; then return 1; fi
  python3 - "$shot" "$width" "$height" <<'PY'
from pathlib import Path
import struct
import sys
path, width, height = sys.argv[1:]
header = Path(path).read_bytes()[:24]
assert header.startswith(b'\x89PNG\r\n\x1a\n')
assert struct.unpack('>II', header[16:24]) == (int(width), int(height)), path
PY
  cp "$shot" "$out/settings-format3-$name.png"
  gs_teardown "$display_dir"
}
capture landscape 1280 720
capture phone-landscape 2400 1080
capture portrait 1080 2400
capture phone-landscape-scrolled 2400 1080 --scrolled
