#!/usr/bin/env bash
# Build the non-mono Android shell and a native-code-free downloadable script pack.
set -euo pipefail
ulimit -c 0
mode=release
case "${1:-}" in
  --debug) mode=debug; shift ;;
  "") ;;
  *) echo "usage: $0 [--debug]" >&2; exit 2 ;;
esac
[[ $# = 0 ]] || { echo "usage: $0 [--debug]" >&2; exit 2; }
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
require_adapter librs_core_ext.so build-rs-core-ext.sh
require_adapter android/arm64/librs_core_ext.so build-rs-core-ext-android.sh
require_adapter android/arm64/THIRD_PARTY_LICENSES.txt build-rs-core-ext-android.sh
if [[ "${COUCHCLIENT_HEAVY_WRAPPED:-}" != android-shell ]]; then
  COUCHCLIENT_HEAVY_WRAPPED=android-shell COUCHCLIENT_SCENEWIRE_ROOT="$SCENEWIRE" \
    exec "$REPO/scripts/heavy.sh" android-shell -- "$REPO/scripts/build-android-shell.sh" "$@"
fi
OUT="$REPO/build"
cd "$REPO"
EDITOR="$(mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
[[ "$("$EDITOR" --version)" = 4.5.1.stable.official.* ]] || { echo 'non-mono Godot 4.5.1 required' >&2; exit 1; }
bash "$REPO/scripts/fetch-android-template.sh"
mkdir -p "$OUT"
rm -f "$OUT/shell.apk" "$OUT/pack-import.log" "$OUT/pack-export.log" \
  "$OUT/shell-import.log" "$OUT/android-export.log" "$OUT/build.json" "$OUT/signing-config.log"
# Recreate only staging trees, leaving evidence and already-served content-addressed packs intact.
python3 - "$REPO" "$RS" "$OUT" <<'PY'
from pathlib import Path
import shutil, subprocess, sys
repo, rs, out = map(Path, sys.argv[1:])
for tree in ['shell', 'pack']:
    if (out / tree).exists():
        shutil.rmtree(out / tree)
    (out / tree).mkdir()
subprocess.run([sys.executable, str(repo / 'scripts/stage-shell.py'),
                str(rs / 'receiver'), str(out / 'shell')], check=True)
shutil.copytree(repo / 'pack-demo', out / 'pack', dirs_exist_ok=True,
                ignore=shutil.ignore_patterns('.godot', '*.uid', '*.import'))
shutil.copy2(rs / 'protocol/golden-24/inline.rs24', out / 'pack/packs/demo/recording.rs24')
ext = out / 'shell/ext'
(ext / 'build/android/arm64').mkdir(parents=True)
# The adapter is used at runtime, not inside the editor. An Android-only descriptor
# lets the standard exporter discover its native library without preloading the Linux
# adapter into the editor. Restore the full descriptor for the desktop leg below.
descriptor = (rs / 'receiver/ext/rs_core.gdextension').read_text()
(ext / 'rs_core.gdextension').write_text('\n'.join(
    line for line in descriptor.splitlines() if not line.startswith(('linux.', 'web.'))
) + '\n')
for name in ['librs_core_ext.so', 'android/arm64/librs_core_ext.so']:
    shutil.copy2(rs / 'receiver/ext/build' / name, ext / 'build' / name)
(out / 'shell/legal/rs_core_ext').mkdir()
shutil.copy2(rs / 'receiver/ext/build/android/arm64/THIRD_PARTY_LICENSES.txt',
             out / 'shell/legal/rs_core_ext/THIRD_PARTY_LICENSES.txt')
PY
run_editor() {
  local project="$1" log="$2"
  shift 2
  if ! env -u DISPLAY -u WAYLAND_DISPLAY timeout 300 "$EDITOR" --headless --path "$project" "$@" > "$OUT/$log" 2>&1; then
    tail -n 50 "$OUT/$log" >&2
    return 1
  fi
  if grep -E 'SCRIPT ERROR:|Parse Error:|Failed to load script' "$OUT/$log"; then return 1; fi
}
run_editor "$OUT/shell" godot-notices.log --script "$REPO/scripts/godot-notices.gd" -- "$OUT/shell/legal/godot"
run_editor "$OUT/pack" pack-import.log --import
run_editor "$OUT/pack" pack-export.log --export-pack Pack "$OUT/demo.pck"
mkdir -p "$OUT/client-pack"
# The existing PCK directory reader also proves no native code sneaked into the pack.
mise exec -- node "$REPO/scripts/inspect-pack.mjs" "$OUT/demo.pck" > "$OUT/pack-files.json"
sha="$(sha256sum "$OUT/demo.pck" | cut -d ' ' -f1)"
python3 "$REPO/tools/sign-pack.py" --pck "$OUT/demo.pck" \
  --fields "$(cat "$REPO/scripts/demo-pack-fields.json")" \
  --key "$REPO/docs/vectors/test-only-key.pem" --out "$OUT/client-pack"
rm "$OUT/demo.pck"
run_editor "$OUT/shell" shell-import.log --import
# Godot's standard signing environment overrides never enter the tracked preset or logs.
# For local release builds, copy the editor's debug signing settings into the staged preset.
if [[ "$mode" = release && -z "${GODOT_ANDROID_KEYSTORE_RELEASE_PATH:-}" ]]; then
  cat > "$OUT/configure-signing.gd" <<'GDSIGN'
extends SceneTree

func _init() -> void:
	_configure.call_deferred()

func _configure() -> void:
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	var preset := ConfigFile.new()
	if preset.load("res://export_presets.cfg") != OK:
		quit(1)
		return
	for entry: Array in [["", "PATH", ""], ["_user", "USER", "_user"], ["_password", "PASSWORD", "_pass"]]:
		var value: String = OS.get_environment("GODOT_ANDROID_KEYSTORE_DEBUG_" + str(entry[1]))
		if value == "":
			value = str(settings.get_setting("export/android/debug_keystore" + str(entry[2])))
		preset.set_value("preset.0.options", "keystore/release" + str(entry[0]), value)
	quit(0 if preset.save("res://export_presets.cfg") == OK else 1)
GDSIGN
  run_editor "$OUT/shell" signing-config.log --editor --script "$OUT/configure-signing.gd"
  rm "$OUT/configure-signing.gd"
elif [[ "$mode" = release ]]; then
  : "${GODOT_ANDROID_KEYSTORE_RELEASE_USER:?set the release keystore alias}"
  : "${GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD:?set the release keystore password}"
fi
run_editor "$OUT/shell" android-export.log "--export-$mode" Android "$OUT/shell.apk"
# Verify the selected engine template, as well as the native adapter below.
template="${GRC_ANDROID_TEMPLATES:-$HOME/.local/share/godot/export_templates/4.5.1.stable}/android_$mode.apk"
python3 - "$template" "$OUT/shell.apk" "$OUT/build.json" "$mode" <<'PYMETA'
from pathlib import Path
import hashlib, json, sys, zipfile
template, apk, report = map(Path, sys.argv[1:4])
engine = 'lib/arm64-v8a/libgodot_android.so'
with zipfile.ZipFile(template) as original, zipfile.ZipFile(apk) as exported:
    engine_bytes = original.read(engine)
    assert exported.read(engine) == engine_bytes, 'packaged Godot engine differs from template'
metadata = {
    'mode': sys.argv[4], 'template': str(template),
    'receiver_sources': json.loads(report.with_name('receiver-sources.json').read_text()),
    'template_sha256': hashlib.sha256(template.read_bytes()).hexdigest(),
    'apk_sha256': hashlib.sha256(apk.read_bytes()).hexdigest(),
    'engine_sha256': hashlib.sha256(engine_bytes).hexdigest(),
}
report.write_text(json.dumps(metadata, indent=2) + '\n')
print(json.dumps(metadata, indent=2))
PYMETA
unzip -Z1 "$OUT/shell.apk" > "$OUT/apk-files.txt"
grep -Fx 'lib/arm64-v8a/librs_core_ext.so' "$OUT/apk-files.txt"
if grep -E '^lib/(armeabi-v7a|x86|x86_64)/' "$OUT/apk-files.txt"; then
  echo 'APK includes an unexpected ABI' >&2; exit 1
fi
# Check actual packaged bytes, rather than just the filename.
unzip -p "$OUT/shell.apk" lib/arm64-v8a/librs_core_ext.so | cmp - "$RS/receiver/ext/build/android/arm64/librs_core_ext.so"
for legal in "${LEGAL_FILES[@]}"; do
  unzip -p "$OUT/shell.apk" "assets/legal/$legal" | cmp - "$OUT/shell/legal/$legal"
done
# The desktop editor binary loads the native adapter on demand, like the receiver's
# .gdignore path. The Android APK has its own exported descriptor.
cp "$RS/receiver/ext/rs_core.gdextension" "$OUT/shell/ext/rs_core.gdextension"
rm -f "$OUT/shell/.godot/extension_list.cfg"
echo "android shell: $OUT/shell.apk"
echo "script pack: $OUT/client-pack/$sha.pck"
echo "manifest: $OUT/client-pack/manifest.json"
