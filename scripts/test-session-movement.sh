#!/usr/bin/env bash
# Exercise explicit B or default A against one retained picture in each installed receiver.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
cd "$REPO"
if [[ ${SESSION_MOVEMENT_ADMITTED:-} != 1 ]]; then
  SESSION_MOVEMENT_ADMITTED=1 exec scripts/heavy.sh session-movement -- "$REPO/scripts/test-session-movement.sh"
fi
unset DISPLAY WAYLAND_DISPLAY GAMESCOPE_WAYLAND_DISPLAY
ulimit -c 0
umask 077
export CouchCoopBuildToLocalMods=false
host="${SESSION_HOST_PROJECT:-${COUCHCLIENT_SESSION_HOST_ROOT:-$SCENEWIRE/../sts2-couch-coop}/tests/CouchCoop.Mod.Tests}"
editor="$(mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
require_adapter librs_core_ext.so build-rs-core-ext.sh
mkdir -p .local
out=$(mktemp -d "$REPO/.local/session-movement.XXXXXX")
echo "Movement evidence $out"
trap 'rm -f "$out/key.pem" "$out"/*/*/hub/{live-token,resources.jsonl}' EXIT
if [[ ${SESSION_PREDICTION:-} == 1 || ${SESSION_REQUIRE_PREDICTION:-} == 1 ]]; then
  unset CouchClientPredictor COUCHCLIENT_SESSION_A COUCHCOOP_SESSION_A VITE_COUCHCLIENT_SESSION_A
fi
if [[ ${SESSION_PREDICTION:-} == 1 ]]; then
  : "${SESSION_PREDICTOR_WASM:?Set the path to the compiled guest}"
  : "${SESSION_PREDICTOR_REPLAY:?Set the path to its replay JSON}"
  SESSION_PREDICTOR_DIGEST=$(sha256sum "$SESSION_PREDICTOR_WASM" | cut -d' ' -f1)
  export SESSION_PREDICTOR_DIGEST
fi
if [[ -z "${SESSION_HOST_DLL:-}" ]]; then
  (cd "$host" && mise exec -- dotnet build -p:CouchCoopBuildToLocalMods=false) >"$out/build.log" || {
    tail -40 "$out/build.log"
    exit 1
  }
fi
[[ -d web/node_modules ]] || mise exec -- pnpm --dir web install --frozen-lockfile
if [[ -z "${SESSION_MOVEMENT_WEB_DIST:-}" ]]; then
  bash scripts/lib/ensure-core.sh wasm
  mise exec -- pnpm --dir web run build --outDir "$out/dist"
fi
bash scripts/lib/ensure-core.sh ext
mkdir -p "$out/scene/.godot"
echo 'list=[]' >"$out/scene/.godot/global_script_class_cache.cfg"
cp "$RS"/fixtures/capture-scale/{loader.gd,scale.tscn,project.godot} "$out/scene/"
cp tests/session_movement_capture.gd "$out/scene/scale.gd"
project="$out/project"
python3 scripts/stage-shell.py "$RS/receiver" "$project" --layered
mkdir -p "$project/ext/build"
cp "$RS/receiver/ext/"{.gdignore,rs_core.gdextension} "$project/ext/"
cp "$RS/receiver/ext/build/librs_core_ext.so" "$project/ext/build/"
cp tests/predictor_replay.gd tests/session_movement_native.gd tests/session_profile_test.gd "$project/"
# Keep mise on the installed toolchain when isolating Godot user data.
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export XDG_DATA_HOME="$out/data"
timeout 60 "$editor" --headless --path "$project" --import >"$out/import.log" 2>&1
if grep -A3 -E '^(SCRIPT ERROR:|ERROR:)' "$out/import.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$project" --script res://session_profile_test.gd >"$out/profile.log" 2>&1 || {
  tail -30 "$out/profile.log"
  exit 1
}
grep -E '^PROFILE_OK [1-9][0-9]*$' "$out/profile.log" || { tail -30 "$out/profile.log"; exit 1; }
if [[ ${SESSION_PREDICTION:-} == 1 ]]; then
  replay=("$SESSION_PREDICTOR_WASM" "$SESSION_PREDICTOR_REPLAY")
  timeout 60 "$editor" --headless --path "$project" --script res://predictor_replay.gd -- "${replay[@]}" | tee "$out/native-replay.log"
  timeout 60 mise exec -- node web/tests/predictor-replay.mjs "${replay[@]}" | tee "$out/web-replay.log"
  grep -Eq '^NATIVE_REPLAY [1-9][0-9]* ' "$out/native-replay.log"
  grep -Eq '^WEB_REPLAY [1-9][0-9]* ' "$out/web-replay.log"
fi
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
  -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' -keyout "$out/key.pem" -out "$project/test.crt" 2>/dev/null
printf '\n[network]\ntls/certificate_bundle_override="res://test.crt"\n' >>"$project/project.godot"
mise exec -- python3 -I tests/session_movement.py "$editor" "$out" "$RS" \
  "${SESSION_HOST_DLL:-$host/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll}" "${SESSION_MOVEMENT_WEB_DIST:-$out/dist}" | tee "$out/result.log"
