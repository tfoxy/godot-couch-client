#!/usr/bin/env bash
# Time the way back from a change of the picture's shape against a local HTTPS host.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
bash "$REPO/scripts/lib/ensure-core.sh" ext
unset DISPLAY WAYLAND_DISPLAY COUCHCLIENT_SESSION_A COUCHCLIENT_SESSION_B
editor="$("$REPO/scripts/lib/godot-editor.sh")"
mkdir -p "$REPO/.local"
out=$(mktemp -d "$REPO/.local/session-return.XXXXXX")
echo "Return evidence $out"
trap 'rm -f "$out/key.pem"' EXIT
export XDG_DATA_HOME="$out/data"
project="$out/project"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$project" --layered
cp "$REPO/tests/"{session_return_test,session_transport_test}.gd "$project/"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=127.0.0.1' \
  -addext 'subjectAltName=IP:127.0.0.1' -keyout "$out/key.pem" -out "$project/test.crt" 2>/dev/null
timeout 45 "$editor" --headless --path "$project" --import >"$out/import.log" 2>&1
printf '\n[network]\ntls/certificate_bundle_override="res://test.crt"\n' >>"$project/project.godot"
timeout 40 "$editor" --headless --path "$project" --check-only -s res://session_return_test.gd >"$out/check.log" 2>&1 \
  || { cat "$out/check.log"; exit 1; }
python3 "$REPO/tests/session_return.py" "$editor" "$out" 2>&1 | tee "$out/result.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$out"/*.log; then exit 1; fi
