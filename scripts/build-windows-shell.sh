#!/usr/bin/env bash
# Cross-build the Windows shell. COUCHCLIENT_LAYERED=0 also stages the legacy demo.
set -euo pipefail
ulimit -c 0
[[ $# = 0 ]] || { echo "usage: $0" >&2; exit 2; }
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
require_adapter windows/x86_64/rs_core_ext.dll build-rs-core-ext-windows.sh
require_session_adapter windows/x86_64/rs_core_ext.dll build-rs-core-ext-windows.sh
require_adapter windows/x86_64/THIRD_PARTY_LICENSES.txt build-rs-core-ext-windows.sh
if [[ "${COUCHCLIENT_HEAVY_WRAPPED:-}" != windows-shell ]]; then
  COUCHCLIENT_HEAVY_WRAPPED=windows-shell COUCHCLIENT_SCENEWIRE_ROOT="$SCENEWIRE" \
    exec "$REPO/scripts/heavy.sh" windows-shell -- "$REPO/scripts/build-windows-shell.sh"
fi
OUT="$REPO/build/windows"
cd "$REPO"
EDITOR="$("$REPO/scripts/lib/godot-editor.sh" --pinned)"
version="$("$EDITOR" --version)"
export COUCHCLIENT_VERSION_NAME="${COUCHCLIENT_VERSION_NAME:-0.0.0-dev+$(git -C "$REPO" rev-parse --short HEAD)}"
unset DISPLAY WAYLAND_DISPLAY
bash "$REPO/scripts/fetch-windows-template.sh"
template="${GRC_WINDOWS_TEMPLATE:-$HOME/.cache/godot-render-stream/templates/4.8-stable/windows_release_x86_64.exe}"
mkdir -p "$OUT"
rm -f "$OUT/shell.exe" "$OUT/shell.pck" "$OUT/rs_core_ext.dll" "$OUT/couch_core_ext.dll" "$OUT/build.json"
# Isolated staging leaves the Android build and its served packs untouched.
python3 - "$REPO" "$RS" "$OUT" "$template" <<'PY'
from pathlib import Path
import os
import shutil, subprocess, sys
repo, rs, out, template = map(Path, sys.argv[1:])
legacy = os.getenv('COUCHCLIENT_LAYERED') == '0'
for name in ['shell', 'pack', 'legal'] if legacy else ['shell', 'legal']:
    shutil.rmtree(out / name, ignore_errors=True)
    (out / name).mkdir()
subprocess.run([sys.executable, str(repo / 'scripts/stage-shell.py'),
                str(rs / 'receiver'), str(out / 'shell'), '--core-target', 'windows', '--desktop-export'], check=True)
presets = out / 'shell/export_presets.cfg'
presets.write_text(presets.read_text().replace('[preset.1.options]',
    '[preset.1.options]\ncustom_template/release="' + template.as_posix() + '"'))
scene = repo / ('shell/shell.tscn' if legacy else 'shell/session/entry.tscn')
if (out / 'shell/shell.tscn').read_bytes() != scene.read_bytes():
    raise SystemExit('Unexpected launch scene')
if legacy:
    shutil.copytree(repo / 'pack-demo', out / 'pack', dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns('.godot', '*.uid', '*.import'))
    shutil.copy2(rs / 'protocol/golden-24/inline.rs24', out / 'pack/packs/demo/recording.rs24')
ext = out / 'shell/ext'
(ext / 'build/windows/x86_64').mkdir(parents=True)
# A Windows-only descriptor avoids loading the runtime adapter into the Linux
# editor (its shutdown is incompatible with this runtime-only extension).
descriptor = (rs / 'receiver/ext/rs_core.gdextension').read_text()
(ext / 'rs_core.gdextension').write_text('\n'.join(
    line for line in descriptor.splitlines() if not line.startswith(('linux.', 'android.', 'web.'))
) + '\n')
shutil.copy2(rs / 'receiver/ext/build/windows/x86_64/rs_core_ext.dll',
             ext / 'build/windows/x86_64/rs_core_ext.dll')
(out / 'shell/legal/rs_core_ext').mkdir()
shutil.copy2(rs / 'receiver/ext/build/windows/x86_64/THIRD_PARTY_LICENSES.txt',
             out / 'shell/legal/rs_core_ext/THIRD_PARTY_LICENSES.txt')
PY
run_editor() {
  local project="$1" log="$2"
  shift 2
  if ! env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$REPO/.local/windows-export-data" timeout 300 "$EDITOR" --headless --path "$project" "$@" > "$OUT/$log" 2>&1; then
    tail -n 50 "$OUT/$log" >&2
    return 1
  fi
  if grep -E 'SCRIPT ERROR:|Parse Error:|Failed to load script' "$OUT/$log"; then return 1; fi
}
run_editor "$OUT/shell" godot-notices.log --script "$REPO/scripts/godot-notices.gd" -- "$OUT/shell/legal/godot"
# The licence and notice files also sit beside shell.exe, where a reader of the folder finds them.
cp -R "$OUT/shell/legal/." "$OUT/legal/"
if [[ ${COUCHCLIENT_LAYERED:-1} == 0 ]]; then
  run_editor "$OUT/pack" pack-import.log --import
  run_editor "$OUT/pack" pack-export.log --export-pack Pack "$OUT/demo.pck"
  mise exec -- node "$REPO/scripts/inspect-pack.mjs" "$OUT/demo.pck" > "$OUT/pack-files.json"
  sha="$(sha256sum "$OUT/demo.pck" | cut -d ' ' -f1)"
  python3 "$REPO/tools/sign-pack.py" --pck "$OUT/demo.pck" \
    --fields "$(cat "$REPO/scripts/demo-pack-fields.json")" \
    --key "$REPO/docs/vectors/test-only-key.pem" --out "$OUT/client-pack"
  rm "$OUT/demo.pck"
fi
run_editor "$OUT/shell" shell-import.log --import
run_editor "$OUT/shell" windows-export.log --export-release 'Windows Desktop' "$OUT/shell.exe"
mise exec -- node "$REPO/scripts/inspect-windows-shell.mjs" "$OUT/shell.pck" > "$OUT/shell-files.json"
run_editor "$OUT/shell" windows-settings.log --main-pack "$OUT/shell.pck" \
  --script "$REPO/shell/check-windows-settings.gd"
run_editor "$OUT/shell" desktop-settings.log --main-pack "$OUT/shell.pck" \
  --script "$REPO/scripts/check-desktop-settings.gd" -- windows
cmp "$OUT/rs_core_ext.dll" "$RS/receiver/ext/build/windows/x86_64/rs_core_ext.dll"
cmp "$OUT/couch_core_ext.dll" "$REPO/shell/core_ext/build/windows/x86_64/couch_core_ext.dll"
for legal in "${LEGAL_FILES[@]}"; do cmp "$OUT/legal/$legal" "$OUT/shell/legal/$legal"; done
python3 - "$OUT" "$template" "$version" <<'PY'
from pathlib import Path
import os
import hashlib, json, sys
out, template = map(Path, sys.argv[1:3])
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
assert (out / 'shell.exe').read_bytes() == template.read_bytes(), 'engine differs from official template'
assert (out / 'shell.pck').stat().st_size > 0
metadata = {
    'entry': 'legacy' if os.getenv('COUCHCLIENT_LAYERED') == '0' else 'layered',
    'schema': 'windows-shell-build/1', 'godot_version': sys.argv[3],
    'app_version': os.environ['COUCHCLIENT_VERSION_NAME'],
    'template': str(template), 'template_sha256': digest(template),
    'shell_sha256': digest(out / 'shell.exe'), 'pck_sha256': digest(out / 'shell.pck'),
    'adapter_sha256': digest(out / 'rs_core_ext.dll'),
    'core_ext_sha256': digest(out / 'couch_core_ext.dll'),
    'receiver_sources': json.loads((out / 'receiver-sources.json').read_text()),
    'renderer': 'forward_plus', 'driver': 'vulkan', 'fullscreen': 'borderless',
    # The official archive contains the D3D12-enabled engine, but no Agility DLLs.
    # The unscored driver switch uses that same engine; Windows validation is separate.
    'd3d12_variant': {'present': True, 'argument': '--rendering-driver d3d12',
                       'agility_sdk_bundled': False, 'validated_on_windows': False},
    'files': sorted(str(p.relative_to(out)) for p in out.glob('*') if p.is_file()),
}
(out / 'build.json').write_text(json.dumps(metadata, indent=2) + '\n')
print(json.dumps(metadata, indent=2))
PY
echo "windows shell: $OUT/shell.exe"
if [[ ${COUCHCLIENT_LAYERED:-1} == 0 ]]; then
  echo "script pack manifest: $OUT/client-pack/manifest.json"
fi
