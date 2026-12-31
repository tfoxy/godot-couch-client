#!/usr/bin/env bash
# Run the headless HTTPS join case. Pass --measure for real-time samples at 30 fps.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
: "${SESSION_PREDICTOR_WASM:?Set the path to the compiled guest}"
bash "$REPO/scripts/lib/ensure-core.sh" ext
unset DISPLAY WAYLAND_DISPLAY COUCHCLIENT_SESSION_A COUCHCLIENT_SESSION_B
editor="$("$REPO/scripts/lib/godot-editor.sh")"
mkdir -p "$REPO/.local"
out=$(mktemp -d "$REPO/.local/session-rejoin.XXXXXX")
echo "Rejoin evidence $out"
trap 'rm -f "$out/key.pem"' EXIT
export XDG_DATA_HOME="$out/data"
project="$out/project"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$project" --layered
cp "$REPO/tests/session_rejoin_test.gd" "$project/"
timeout 45 "$editor" --headless --path "$project" --import >"$out/import.log" 2>&1
timeout 40 "$editor" --headless --path "$project" --check-only -s res://session_rejoin_test.gd >"$out/check.log" 2>&1
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=127.0.0.1' \
  -addext 'subjectAltName=IP:127.0.0.1' -keyout "$out/key.pem" -out "$project/test.crt" 2>/dev/null
printf '\n[network]\ntls/certificate_bundle_override="res://test.crt"\n' >>"$project/project.godot"
python3 "$REPO/tests/session_rejoin.py" "$editor" "$out" "$SESSION_PREDICTOR_WASM" "$@" 2>&1 | tee "$out/result.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$out"/*.log; then exit 1; fi
