#!/usr/bin/env bash
# Render a staged layered client against the standalone HTTP and HTTPS host and capture fixture,
# over the relay, over WebTransport and with WebTransport's UDP port closed. Then check its sound
# against Scenewire's live host.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
cd "$REPO"
if [[ ${SESSION_NATIVE_ADMITTED:-} != 1 ]]; then
  SESSION_NATIVE_ADMITTED=1 exec scripts/heavy.sh session-native --cpu 3-6 -- "$REPO/scripts/test-session-native.sh" "$@"
fi
unset DISPLAY WAYLAND_DISPLAY
# Exercise default clients against a host that offers only live view.
export COUCHCOOP_SESSION_B=0
unset COUCHCOOP_SESSION_HOST_BIND
export CouchCoopBuildToLocalMods=false
host="${SESSION_HOST_PROJECT:-$SCENEWIRE/../sts2-couch-coop/tests/CouchCoop.Mod.Tests}"
editor="$(mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
require_adapter librs_core_ext.so build-rs-core-ext.sh
net="$RS/capture/build/librender_stream_net.so"
[[ -f "$net" ]] || { echo "Missing $net. Build Scenewire's capture with its net module." >&2; exit 1; }
[[ -x "$RS/capture/build/rs_live_host" ]] || { echo "Missing $RS/capture/build/rs_live_host. Build Scenewire's capture." >&2; exit 1; }
bash scripts/lib/ensure-core.sh ext
mkdir -p .local
out=$(mktemp -d "$REPO/.local/session-native.XXXXXX")
echo "Evidence $out"
if [[ -z "${SESSION_HOST_DLL:-}" ]]; then
  (cd "$host" && dotnet build -p:CouchCoopBuildToLocalMods=false) >"$out/build.log" || { tail -40 "$out/build.log"; exit 1; }
fi
project="$out/project"
python3 scripts/stage-shell.py "$RS/receiver" "$project" --layered
mkdir -p "$project/ext/build"
cp "$RS/receiver/ext/"{.gdignore,rs_core.gdextension} "$project/ext/"
cp "$RS/receiver/ext/build/librs_core_ext.so" "$project/ext/build/"
cp tests/session_native_test.gd tests/session_sound_native_test.gd "$project/"
export XDG_DATA_HOME="$out/data"
timeout 45 "$editor" --headless --path "$project" --import >"$out/import.log" 2>&1
if grep -A3 -E '^(SCRIPT ERROR:|ERROR:)' "$out/import.log"; then exit 1; fi
python3 tests/session_native.py "$editor" "$out" "$RS" "${SESSION_HOST_DLL:-$host/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll}" | tee "$out/result.log"
# Sound has its own control stub: the standalone host offers none.
python3 tests/session_sound.py "$editor" "$out" "$RS" | tee "$out/sound.log"
