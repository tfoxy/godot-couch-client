#!/usr/bin/env bash
# Build the Android shell. COUCHCLIENT_LAYERED=0 also stages the legacy demo.
#
# Environment (all optional):
#   COUCHCLIENT_GODOT          Godot editor binary of the pinned version (default: the mise-managed one).
#   COUCHCLIENT_VERSION_NAME   versionName stamped into the staged preset (default 0.0.0-dev+<commit>).
#   COUCHCLIENT_VERSION_CODE   versionCode stamped into the staged preset (default 1).
#   COUCHCLIENT_ANDROID_ARGS   Engine and user arguments to build into the APK, for a device check. Godot 4.7
#                              and later ignore arguments that another app or adb passes at launch.
#   COUCHCLIENT_ENGINE         "own" exports with the template that engine/build-android-template.sh builds, "official"
#                              with the official Godot one. Default: own, and official for --debug, which has no own one.
#   COUCHCLIENT_EXPECTED_CERT_SHA256
#                              Release signer certificate SHA-256 the APK must carry. Required in CI.
#   GODOT_ANDROID_KEYSTORE_RELEASE_PATH/_USER/_PASSWORD
#                              Godot's release signing overrides. Without them a local release build
#                              signs with the editor's debug keystore.
set -euo pipefail
ulimit -c 0
mode=release
args=("$@")
case "${1:-}" in
  --debug) mode=debug; shift ;;
  "") ;;
  *) echo "usage: $0 [--debug]" >&2; exit 2 ;;
esac
[[ $# = 0 ]] || { echo "usage: $0 [--debug]" >&2; exit 2; }
default_engine=own
[[ "$mode" = release ]] || default_engine=official
export COUCHCLIENT_ENGINE="${COUCHCLIENT_ENGINE:-$default_engine}"
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
require_adapter librs_core_ext.so build-rs-core-ext.sh
require_adapter android/arm64/librs_core_ext.so build-rs-core-ext-android.sh
require_session_adapter android/arm64/librs_core_ext.so build-rs-core-ext-android.sh
require_adapter android/arm64/THIRD_PARTY_LICENSES.txt build-rs-core-ext-android.sh
CORE_BUILD="$REPO/shell/core_ext/build"
[[ -f "$CORE_BUILD/libcouch_core_ext.so" ]] || {
  echo 'Missing desktop core extension. Run scripts/build-core-ext.sh.' >&2; exit 1;
}
# CI runners have no machine-wide admission queue and run one build per job: run directly there.
if [[ "${COUCHCLIENT_HEAVY_WRAPPED:-}" != android-shell && "${CI:-}" != true ]]; then
  # The engine build queues for its own share, so it runs before this script takes one.
  if [[ "$COUCHCLIENT_ENGINE" = own && "$mode" = release ]]; then "$REPO/engine/build-android-template.sh" > /dev/null; fi
  COUCHCLIENT_HEAVY_WRAPPED=android-shell COUCHCLIENT_SCENEWIRE_ROOT="$SCENEWIRE" \
    exec "$REPO/scripts/heavy.sh" android-shell -- "$REPO/scripts/build-android-shell.sh" "${args[@]}"
fi
OUT="$REPO/build"
cd "$REPO"
EDITOR="$("$REPO/scripts/lib/godot-editor.sh" --pinned)"
if command -v mise > /dev/null 2>&1; then NODE=(mise exec -- node); else NODE=(node); fi
NDK="${ANDROID_NDK_HOME:-$HOME/.local/android-sdk/ndk/27.2.12479018}"
NDK_BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
llvm_tool() {
  if [[ -x "$NDK_BIN/$1" ]]; then echo "$NDK_BIN/$1"
  elif command -v "$1" > /dev/null 2>&1; then command -v "$1"
  else echo "missing $1: install the Android NDK or put $1 on PATH" >&2; return 1
  fi
}
STRIP="$(llvm_tool llvm-strip)"
READELF="$(llvm_tool llvm-readelf)"
VERSION_NAME="${COUCHCLIENT_VERSION_NAME:-0.0.0-dev+$(git -C "$REPO" rev-parse --short HEAD)}"
VERSION_CODE="${COUCHCLIENT_VERSION_CODE:-1}"
# Android accepts version codes from 1 to 2100000000.
[[ "$VERSION_CODE" =~ ^[1-9][0-9]{0,9}$ ]] && (( VERSION_CODE <= 2100000000 )) ||
  { echo "invalid version code: $VERSION_CODE" >&2; exit 1; }
[[ "$VERSION_NAME" =~ ^[0-9A-Za-z.+-]+$ ]] || { echo "invalid version name: $VERSION_NAME" >&2; exit 1; }
if [[ "$mode" = release && "${CI:-}" = true && -z "${COUCHCLIENT_EXPECTED_CERT_SHA256:-}" ]]; then
  echo 'COUCHCLIENT_EXPECTED_CERT_SHA256 is required for CI release builds' >&2; exit 1
fi
if [[ -n "${COUCHCLIENT_ANDROID_ARGS:-}" && ( "${CI:-}" = true || -n "${GODOT_ANDROID_KEYSTORE_RELEASE_PATH:-}" ) ]]; then
  echo 'COUCHCLIENT_ANDROID_ARGS is for local device checks, not for CI builds or the release key' >&2; exit 1
fi
bash "$REPO/scripts/fetch-android-template.sh"
template="${GRC_ANDROID_TEMPLATES:-$HOME/.local/share/godot/export_templates/4.8.stable}/android_$mode.apk"
case "$COUCHCLIENT_ENGINE" in
  official) own_template='' ;;
  own)
    [[ "$mode" = release ]] || { echo 'COUCHCLIENT_ENGINE=own has no debug template' >&2; exit 1; }
    own_template="$("$REPO/engine/build-android-template.sh" | tail -n 1)"
    template="$own_template" ;;
  *) echo "invalid COUCHCLIENT_ENGINE: $COUCHCLIENT_ENGINE" >&2; exit 2 ;;
esac
mkdir -p "$OUT"
rm -f "$OUT/shell.apk" "$OUT/pack-import.log" "$OUT/pack-export.log" \
  "$OUT/shell-import.log" "$OUT/android-export.log" "$OUT/build.json" "$OUT/export-config.log" \
  "$OUT/apk-certs.txt" "$OUT/export-tools.txt"
# Recreate only staging trees, leaving evidence and already-served content-addressed packs intact.
PACKAGE="$(COUCHCLIENT_OWN_TEMPLATE="$own_template" python3 - "$REPO" "$RS" "$OUT" "$VERSION_NAME" "$VERSION_CODE" "$mode" <<'PY'
from pathlib import Path
import json, os
import re, shutil, subprocess, sys
repo, rs, out = map(Path, sys.argv[1:4])
version_name, version_code, mode = sys.argv[4:7]
legacy = os.getenv('COUCHCLIENT_LAYERED') == '0'
for tree in ['shell', 'pack'] if legacy else ['shell']:
    if (out / tree).exists():
        shutil.rmtree(out / tree)
    (out / tree).mkdir()
subprocess.run([sys.executable, str(repo / 'scripts/stage-shell.py'),
                str(rs / 'receiver'), str(out / 'shell'), '--core-target', 'android',
                *(['--debug-checks'] if mode == 'debug' else [])],
               check=True, stdout=sys.stderr)
scene = repo / ('shell/shell.tscn' if legacy else 'shell/session/entry.tscn')
if (out / 'shell/shell.tscn').read_bytes() != scene.read_bytes():
    raise SystemExit('Unexpected launch scene')
if legacy:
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
# Stamp the version into the staged copies only; the tracked preset and project stay at 0.0.0.
def stamp(path, section, key, value):
    lines = path.read_text().splitlines()
    start = lines.index(f'[{section}]') + 1
    end = next((i for i in range(start, len(lines)) if lines[i].startswith('[')), len(lines))
    while end > start and not lines[end - 1].strip():
        end -= 1
    entry = f'{key}={value}'
    found = [i for i in range(start, end) if lines[i].startswith(key + '=')]
    if found:
        lines[found[0]] = entry
    else:
        lines.insert(end, entry)
    path.write_text('\n'.join(lines) + '\n')
preset = out / 'shell/export_presets.cfg'
stamp(preset, 'preset.0.options', 'version/code', version_code)
stamp(preset, 'preset.0.options', 'version/name', f'"{version_name}"')
if os.getenv('COUCHCLIENT_OWN_TEMPLATE'):
    stamp(preset, 'preset.0.options', 'custom_template/release', json.dumps(os.environ['COUCHCLIENT_OWN_TEMPLATE']))
if os.getenv('COUCHCLIENT_ANDROID_ARGS'):
    stamp(preset, 'preset.0.options', 'command_line/extra_args', json.dumps(os.environ['COUCHCLIENT_ANDROID_ARGS']))
stamp(out / 'shell/project.godot', 'application', 'config/version', f'"{version_name}"')
package = re.search(r'^package/unique_name="([^"]+)"$', preset.read_text(), re.M)
print(package.group(1))
PY
)"
ADAPTER="$RS/receiver/ext/build/android/arm64/librs_core_ext.so"
STAGED_ADAPTER="$OUT/shell/ext/build/android/arm64/librs_core_ext.so"
CORE_LIBRARY="$CORE_BUILD/android/arm64/libcouch_core_ext.so"
STAGED_CORE="$OUT/shell/core_ext/build/android/arm64/libcouch_core_ext.so"
cmp "$CORE_LIBRARY" "$STAGED_CORE"
# The adapter is built with debug info for symbolication; the APK ships a debug-stripped copy.
"$STRIP" --strip-debug "$STAGED_ADAPTER"
if "$READELF" -S --wide "$STAGED_ADAPTER" | grep -F '.debug_'; then
  echo 'stripped adapter still has debug sections' >&2; exit 1
fi
if "$READELF" -S --wide "$STAGED_CORE" | grep -E '\.debug_|\.symtab'; then
  echo 'stripped core extension still has debug sections or a symbol table' >&2; exit 1
fi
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
if [[ ${COUCHCLIENT_LAYERED:-1} == 0 ]]; then
  run_editor "$OUT/pack" pack-import.log --import
  run_editor "$OUT/pack" pack-export.log --export-pack Pack "$OUT/demo.pck"
  mkdir -p "$OUT/client-pack"
  # The existing PCK directory reader also proves no native code sneaked into the pack.
  "${NODE[@]}" "$REPO/scripts/inspect-pack.mjs" "$OUT/demo.pck" > "$OUT/pack-files.json"
  sha="$(sha256sum "$OUT/demo.pck" | cut -d ' ' -f1)"
  python3 "$REPO/tools/sign-pack.py" --pck "$OUT/demo.pck" \
    --fields "$(cat "$REPO/scripts/demo-pack-fields.json")" \
    --key "$REPO/docs/vectors/test-only-key.pem" --out "$OUT/client-pack"
  rm "$OUT/demo.pck"
fi
run_editor "$OUT/shell" shell-import.log --import
# One editor run reads the JDK and Android SDK the export uses. Godot takes them from its editor
# settings, which default to JAVA_HOME and ANDROID_HOME, so apksigner below checks the APK with the
# same tools. Godot's standard signing environment overrides never enter the tracked preset or logs.
# For local release builds without them, the run also copies the editor's debug signing settings into
# the staged preset.
configure_signing=0
if [[ "$mode" = release && -z "${GODOT_ANDROID_KEYSTORE_RELEASE_PATH:-}" ]]; then
  configure_signing=1
elif [[ "$mode" = release ]]; then
  : "${GODOT_ANDROID_KEYSTORE_RELEASE_USER:?set the release keystore alias}"
  : "${GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD:?set the release keystore password}"
fi
cat > "$OUT/configure-export.gd" <<'GDCONFIG'
extends SceneTree

func _init() -> void:
	_configure.call_deferred()

func _configure() -> void:
	# Wait for the editor to join its initial scan thread before quitting.
	var filesystem := EditorInterface.get_resource_filesystem()
	if filesystem.is_scanning():
		await filesystem.sources_changed
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	var tools := FileAccess.open(OS.get_environment("COUCHCLIENT_EXPORT_TOOLS"), FileAccess.WRITE)
	if tools == null:
		quit(1)
		return
	tools.store_line(str(settings.get_setting("export/android/java_sdk_path")))
	tools.store_line(str(settings.get_setting("export/android/android_sdk_path")))
	tools.close()
	if OS.get_environment("COUCHCLIENT_CONFIGURE_SIGNING") != "1":
		quit(0)
		return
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
GDCONFIG
COUCHCLIENT_EXPORT_TOOLS="$OUT/export-tools.txt" COUCHCLIENT_CONFIGURE_SIGNING="$configure_signing" \
  run_editor "$OUT/shell" export-config.log --editor --script "$OUT/configure-export.gd"
rm "$OUT/configure-export.gd"
{ read -r JDK; read -r SDK; } < "$OUT/export-tools.txt"
run_editor "$OUT/shell" android-export.log "--export-$mode" Android "$OUT/shell.apk"
# Every build verifies the signature with the export's tools; a release certificate, when expected,
# must have signed the APK.
APKSIGNER="$(ls -1d "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -n 1 || true)"
[[ -n "$JDK" && -x "$JDK/bin/java" ]] || { echo "no java under the export's JDK path: '$JDK'" >&2; exit 1; }
[[ -n "$APKSIGNER" && -x "$APKSIGNER" ]] ||
  { echo "no apksigner under the export's Android SDK: '$SDK/build-tools'" >&2; exit 1; }
PATH="$JDK/bin:$PATH" JAVA_HOME="$JDK" "$APKSIGNER" verify --print-certs "$OUT/shell.apk" > "$OUT/apk-certs.txt"
# apksigner labels the first signer "Signer #1", "Signer:", "V3.0 Signer:" or
# "Signer (minSdkVersion=…)" depending on its version and the signing schemes; take the first
# SHA-256 line in any of those forms.
cert="$(sed -n -E 's/^(V[0-9.]+ )?Signer( #1| \([^)]*\))?:? certificate SHA-256 digest: //p' \
  "$OUT/apk-certs.txt" | head -n 1)"
if [[ ! "$cert" =~ ^[0-9a-f]{64}$ ]]; then
  echo 'apksigner reported no signer certificate; its output:' >&2
  cat "$OUT/apk-certs.txt" >&2
  echo 'signing lines from the export log:' >&2
  grep -iE 'sign|keystore|error|warn' "$OUT/android-export.log" | tail -n 30 >&2 || true
  exit 1
fi
# The scanner needs CAMERA and VIBRATE: without VIBRATE a vibration does nothing, and says nothing.
# Without CHANGE_WIFI_MULTICAST_STATE a host's announcements never reach the app.
AAPT2="$(dirname "$APKSIGNER")/aapt2"
[[ -x "$AAPT2" ]] || { echo "no aapt2 beside apksigner: '$AAPT2'" >&2; exit 1; }
"$AAPT2" dump permissions "$OUT/shell.apk" > "$OUT/apk-permissions.txt"
for permission in CAMERA VIBRATE CHANGE_WIFI_MULTICAST_STATE; do
  grep -Fq "uses-permission: name='android.permission.$permission'" "$OUT/apk-permissions.txt" ||
    { echo "APK is missing the $permission permission" >&2; exit 1; }
done
if [[ -n "${COUCHCLIENT_EXPECTED_CERT_SHA256:-}" ]]; then
  expected="$(tr 'A-F' 'a-f' <<< "${COUCHCLIENT_EXPECTED_CERT_SHA256//:/}")"
  [[ "$cert" = "$expected" ]] ||
    { echo "APK signer certificate $cert is not the expected release certificate" >&2; exit 1; }
fi
# Verify the selected engine template, as well as the native adapter below.
python3 - "$template" "$OUT/shell.apk" "$OUT/build.json" "$mode" "$ADAPTER" "$STAGED_ADAPTER" \
  "$VERSION_NAME" "$VERSION_CODE" "$PACKAGE" "$cert" "$STAGED_CORE" <<'PYMETA'
from pathlib import Path
import os
import hashlib, json, sys, zipfile
template, apk, report = map(Path, sys.argv[1:4])
adapter, stripped = map(Path, sys.argv[5:7])
engine = 'lib/arm64-v8a/libgodot_android.so'
with zipfile.ZipFile(template) as original, zipfile.ZipFile(apk) as exported:
    source = 'shell/shell.gd' if os.getenv('COUCHCLIENT_LAYERED') == '0' else 'shell/session/entry.gd'
    assert exported.read('assets/shell.gd') == Path(source).read_bytes(), 'wrong entry in APK'
    if source == 'shell/session/entry.gd':
        assert exported.read('assets/' + source) == Path(source).read_bytes(), 'wrong session script in APK'
    engine_bytes = original.read(engine)
    assert exported.read(engine) == engine_bytes, 'packaged Godot engine differs from template'
metadata = {
    'entry': 'legacy' if os.getenv('COUCHCLIENT_LAYERED') == '0' else 'layered',
    'launch_args': os.getenv('COUCHCLIENT_ANDROID_ARGS', ''),
    'mode': sys.argv[4], 'template': str(template), 'engine': os.environ['COUCHCLIENT_ENGINE'],
    'receiver_sources': json.loads(report.with_name('receiver-sources.json').read_text()),
    'template_sha256': hashlib.sha256(template.read_bytes()).hexdigest(),
    'apk_sha256': hashlib.sha256(apk.read_bytes()).hexdigest(),
    'engine_sha256': hashlib.sha256(engine_bytes).hexdigest(),
    'adapter_sha256': hashlib.sha256(adapter.read_bytes()).hexdigest(),
    'adapter_stripped_sha256': hashlib.sha256(stripped.read_bytes()).hexdigest(),
    'core_ext_sha256': hashlib.sha256(Path(sys.argv[11]).read_bytes()).hexdigest(),
    'version_name': sys.argv[7], 'version_code': int(sys.argv[8]), 'package': sys.argv[9],
    'signer_cert_sha256': sys.argv[10] or None,
}
report.write_text(json.dumps(metadata, indent=2) + '\n')
print(json.dumps(metadata, indent=2))
PYMETA
unzip -Z1 "$OUT/shell.apk" > "$OUT/apk-files.txt"
grep -Fx 'lib/arm64-v8a/librs_core_ext.so' "$OUT/apk-files.txt"
grep -Fx 'lib/arm64-v8a/libcouch_core_ext.so' "$OUT/apk-files.txt"
# ICU's line breaking data: without it Thai, Japanese and Chinese cannot break inside a sentence.
grep -Fx 'assets/icudt_godot.dat' "$OUT/apk-files.txt" || { echo 'APK lacks the line breaking data' >&2; exit 1; }
if [[ "$mode" = release ]] && grep -F 'assets/shell/scan/camera_check' "$OUT/apk-files.txt"; then
  echo 'release APK carries the debug camera check' >&2; exit 1
fi
if grep -E '^lib/(armeabi-v7a|x86|x86_64)/' "$OUT/apk-files.txt"; then
  echo 'APK includes an unexpected ABI' >&2; exit 1
fi
# Check actual packaged bytes, rather than just the filename: the APK carries the stripped copy.
unzip -p "$OUT/shell.apk" lib/arm64-v8a/librs_core_ext.so | cmp - "$STAGED_ADAPTER"
unzip -p "$OUT/shell.apk" lib/arm64-v8a/libcouch_core_ext.so | cmp - "$STAGED_CORE"
unzip -p "$OUT/shell.apk" assets/core_ext/couch_core.gdextension | cmp - "$OUT/shell/core_ext/couch_core.gdextension"
unzip -p "$OUT/shell.apk" assets/.godot/extension_list.cfg | grep -Fx 'res://core_ext/couch_core.gdextension'
for legal in "${LEGAL_FILES[@]}"; do
  unzip -p "$OUT/shell.apk" "assets/legal/$legal" | cmp - "$OUT/shell/legal/$legal"
done
# The desktop editor binary loads the native adapter on demand, like the receiver's
# .gdignore path. The Android APK has its own exported descriptor.
cp "$RS/receiver/ext/rs_core.gdextension" "$OUT/shell/ext/rs_core.gdextension"
cp "$REPO/shell/core_ext/couch_core.gdextension" "$OUT/shell/core_ext/couch_core.gdextension"
cp "$CORE_BUILD/libcouch_core_ext.so" "$OUT/shell/core_ext/build/libcouch_core_ext.so"
# The desktop core must load at startup, while the adapter loads on demand.
printf 'res://core_ext/couch_core.gdextension\n' > "$OUT/shell/.godot/extension_list.cfg"
echo "android shell: $OUT/shell.apk"
if [[ ${COUCHCLIENT_LAYERED:-1} == 0 ]]; then
  echo "script pack: $OUT/client-pack/$sha.pck"
  echo "manifest: $OUT/client-pack/manifest.json"
fi
