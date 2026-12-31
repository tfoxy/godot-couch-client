#!/usr/bin/env bash
# The downloads of the way back from a change of the picture's shape, and its timing, against
# local hosts.
set -euo pipefail
export COUCHCLIENT_LANG=en
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
bash "$REPO/scripts/lib/ensure-core.sh" ext
unset DISPLAY WAYLAND_DISPLAY COUCHCLIENT_SESSION_A COUCHCLIENT_SESSION_B
editor="$("$REPO/scripts/lib/godot-editor.sh")"
mkdir -p "$REPO/.local"
out=$(mktemp -d "$REPO/.local/session-return.XXXXXX")
echo "Return evidence $out"
trap 'rm -f "$out/key.pem" "$out/untrusted.pem"' EXIT
export XDG_DATA_HOME="$out/data"
project="$out/project"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$project" --layered
cp "$REPO/tests/"{session_download_test,session_return_test,session_transport_test}.gd "$project/"
# The host's certificate, a trusted one for another name, and one that nobody trusts.
certificate() {
  openssl req -x509 -key "$out/key.pem" -days 1 -subj "/CN=$1" -addext "subjectAltName=$2" -out "$3" 2>/dev/null
}
openssl genrsa -out "$out/key.pem" 2048 2>/dev/null
certificate 127.0.0.1 IP:127.0.0.1,IP:::1,DNS:localhost "$project/test.crt"
certificate other.example DNS:other.example "$out/other.crt"
# A key of its own, or the trusted certificate of the same name would vouch for it.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=stranger -addext 'subjectAltName=IP:127.0.0.1' \
  -keyout "$out/untrusted.pem" -out "$out/untrusted.crt" 2>/dev/null
cat "$project/test.crt" "$out/other.crt" >"$project/trusted.crt"
timeout 45 "$editor" --headless --path "$project" --import >"$out/import.log" 2>&1
printf '\n[network]\ntls/certificate_bundle_override="res://trusted.crt"\n' >>"$project/project.godot"
for script in session_download_test.gd session_return_test.gd shell/session/{host,polled_downloads}.gd; do
  timeout 40 "$editor" --headless --path "$project" --check-only -s "res://$script" >>"$out/check.log" 2>&1 \
    || { cat "$out/check.log"; exit 1; }
done
# The hosts here fail on purpose, which the engine reports.
python3 "$REPO/tests/session_download.py" "$editor" "$out" 2>&1 | tee "$out/download.txt"
grep -Eq '^Session download: [1-9][0-9]* passed, 0 failed' "$out/download.txt"
python3 "$REPO/tests/session_return.py" "$editor" "$out" 2>&1 | tee "$out/result.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$out"/*.log; then exit 1; fi
