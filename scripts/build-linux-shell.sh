#!/usr/bin/env bash
# Export the layered Linux x86-64 shell using the official release template.
set -euo pipefail
ulimit -c 0
[[ $# = 0 && ${COUCHCLIENT_LAYERED:-1} = 1 ]] || { echo "usage: $0 (layered client only)" >&2; exit 2; }
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
for file in librs_core_ext.so THIRD_PARTY_LICENSES.txt; do
  [[ -f "$RS/receiver/ext/build/$file" ]] || { echo "Missing $file. Run scripts/build-linux-adapter.sh." >&2; exit 1; }
done
require_session_adapter librs_core_ext.so scripts/build-linux-adapter.sh
if [[ ${COUCHCLIENT_HEAVY_WRAPPED:-} != linux-shell ]]; then
  COUCHCLIENT_HEAVY_WRAPPED=linux-shell COUCHCLIENT_SCENEWIRE_ROOT="$SCENEWIRE" \
    exec "$REPO/scripts/heavy.sh" linux-shell -- "$REPO/scripts/build-linux-shell.sh"
fi
cd "$REPO"
python3 "$REPO/scripts/check-linux-elf.py" "$RS/receiver/ext/build/librs_core_ext.so"
unset DISPLAY WAYLAND_DISPLAY
OUT="$REPO/build/linux"
EDITOR="$("$REPO/scripts/lib/godot-editor.sh" --pinned)"
version="$("$EDITOR" --version)"
export COUCHCLIENT_VERSION_NAME="${COUCHCLIENT_VERSION_NAME:-0.0.0-dev+$(git -C "$REPO" rev-parse --short HEAD)}"
bash "$REPO/scripts/fetch-linux-template.sh"
template="${GRC_LINUX_TEMPLATE:-$HOME/.cache/godot-render-stream/templates/4.8-stable/linux_release.x86_64}"
mkdir -p "$OUT"
rm -rf "$OUT/shell" "$OUT/export"
rm -f "$OUT/build.json" "$OUT/godot-couch-x86_64.AppImage"
mkdir -p "$OUT/export"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$OUT/shell" --layered --desktop-export
python3 - "$RS" "$OUT" "$template" <<'PY'
from pathlib import Path
import json, shutil, sys
rs, out, template = map(Path, sys.argv[1:])
presets = out / 'shell/export_presets.cfg'
presets.write_text(presets.read_text().replace('[preset.2.options]',
    '[preset.2.options]\ncustom_template/release=' + json.dumps(str(template.resolve()))))
ext = out / 'shell/ext'
(ext / 'build').mkdir(parents=True)
# The runtime adapter must be present in the export without loading into the editor.
descriptor = (rs / 'receiver/ext/rs_core.gdextension').read_text()
(ext / 'rs_core.gdextension').write_text('\n'.join(
    line.replace('linux.x86_64', 'linux.release.x86_64')
    for line in descriptor.splitlines() if not line.startswith(('windows.', 'android.', 'web.'))
) + '\n')
shutil.copy2(rs / 'receiver/ext/build/librs_core_ext.so', ext / 'build/librs_core_ext.so')
(out / 'shell/legal/rs_core_ext').mkdir()
shutil.copy2(rs / 'receiver/ext/build/THIRD_PARTY_LICENSES.txt', out / 'shell/legal/rs_core_ext')
PY
run_editor() {
  local log="$1"
  shift
  if ! XDG_DATA_HOME="$REPO/.local/linux-export-data" timeout 300 "$EDITOR" --headless --path "$OUT/shell" "$@" > "$OUT/$log" 2>&1; then
    tail -50 "$OUT/$log" >&2
    return 1
  fi
  if grep -E 'SCRIPT ERROR:|Parse Error:|Failed to load script' "$OUT/$log"; then return 1; fi
}
run_editor godot-notices.log --script "$REPO/scripts/godot-notices.gd" -- "$OUT/shell/legal/godot"
cp -R "$OUT/shell/legal" "$OUT/export/legal"
run_editor shell-import.log --import
run_editor check-only.log --check-only --script res://self_check.gd
mapfile -t scenes < <(find "$OUT/shell" -name '*.tscn' -printf 'res://%P\n' | LC_ALL=C sort)
run_editor scene-parse.log --check-only --script "$REPO/scripts/check-linux-scenes.gd"
run_editor scenes-before.log --script "$REPO/scripts/check-linux-scenes.gd" -- "${scenes[@]}"
python3 "$REPO/scripts/linux-scene-ids.py" "$OUT/shell"
run_editor linux-export.log --export-release 'Linux Desktop' "$OUT/export/godot-couch"
mise exec -- node "$REPO/scripts/inspect-windows-shell.mjs" "$OUT/export/godot-couch.pck" linux > "$OUT/shell-files.json"
run_editor linux-settings.log --main-pack "$OUT/export/godot-couch.pck" --script "$REPO/scripts/check-desktop-settings.gd" -- linux
run_editor scenes-after.log --main-pack "$OUT/export/godot-couch.pck" \
  --script "$REPO/scripts/check-linux-scenes.gd" -- "${scenes[@]}"
grep '^Scene trees ' "$OUT/scenes-before.log" > "$OUT/trees-before.txt"
grep '^Scene trees ' "$OUT/scenes-after.log" > "$OUT/trees-after.txt"
cmp "$OUT/trees-before.txt" "$OUT/trees-after.txt"
cmp "$OUT/export/godot-couch" "$template"
cmp "$OUT/export/librs_core_ext.so" "$RS/receiver/ext/build/librs_core_ext.so"
cmp "$OUT/export/libcouch_core_ext.so" "$REPO/shell/core_ext/build/libcouch_core_ext.so"
for legal in "${LEGAL_FILES[@]}"; do cmp "$OUT/export/legal/$legal" "$OUT/shell/legal/$legal"; done
XDG_DATA_HOME="$REPO/.local/linux-export-check" timeout 30 "$OUT/export/godot-couch" --headless -- --self-check > "$OUT/self-check.log" 2>&1 ||
  { cat "$OUT/self-check.log" >&2; exit 1; }
"$REPO/scripts/package-linux-shell.sh"
python3 - "$OUT" "$template" "$version" <<'PY'
from pathlib import Path
import hashlib, json, os, sys
out, template = map(Path, sys.argv[1:3])
def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()
check = [json.loads(line) for line in (out / 'self-check.log').read_text().splitlines() if line.startswith('{')]
assert check == [{'ok': True, 'version': os.environ['COUCHCLIENT_VERSION_NAME'],
                  'extensions': ['CouchCore', 'RsCore'], 'main_scene': True, 'line_breaks': True}], check
metadata = {
    'entry': 'layered', 'schema': 'linux-shell-build/1', 'godot_version': sys.argv[3],
    'appimage_sha256': digest(out / 'godot-couch-x86_64.AppImage'),
    'app_version': os.environ['COUCHCLIENT_VERSION_NAME'],
    'template': str(template), 'template_sha256': digest(template),
    'shell_sha256': digest(out / 'export/godot-couch'),
    'pck_sha256': digest(out / 'export/godot-couch.pck'),
    'adapter_sha256': digest(out / 'export/librs_core_ext.so'),
    'core_ext_sha256': digest(out / 'export/libcouch_core_ext.so'),
    'receiver_sources': json.loads((out / 'receiver-sources.json').read_text()),
    'renderer': 'forward_plus', 'driver': 'vulkan', 'fullscreen': 'borderless',
    'files': sorted(str(p.relative_to(out / 'export')) for p in (out / 'export').rglob('*') if p.is_file()),
}
(out / 'build.json').write_text(json.dumps(metadata, indent=2) + '\n')
print(json.dumps(metadata, indent=2))
PY
echo "linux shell: $OUT/godot-couch-x86_64.AppImage"
