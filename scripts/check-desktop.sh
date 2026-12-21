#!/usr/bin/env bash
# Desktop acceptance runner: real pack HTTP, original receiver oracle, private rendered replay.
set -euo pipefail
only_bad=0
case "${1:-}" in --bad-sha-only) only_bad=1 ;; "") ;; *) echo "usage: $0 [--bad-sha-only]" >&2; exit 2 ;; esac
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
BUILD="$REPO/build"
OUT="$REPO/artifacts/shell"
if [[ "${COUCHCLIENT_HEAVY_WRAPPED:-}" != check-desktop ]]; then
  COUCHCLIENT_HEAVY_WRAPPED=check-desktop COUCHCLIENT_SCENEWIRE_ROOT="$SCENEWIRE" \
    exec "$REPO/scripts/heavy.sh" check-desktop -- "$REPO/scripts/check-desktop.sh" "$@"
fi
cd "$REPO"
EDITOR="$(mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
[[ -f "$BUILD/shell/project.godot" && -f "$BUILD/client-pack/manifest.json" ]] &&
  cmp -s "$BUILD/shell/shell.gd" "$REPO/shell/shell.gd" || {
  echo 'Run COUCHCLIENT_LAYERED=0 scripts/build-android-shell.sh to stage the shell and demo pack first.' >&2
  exit 1
}
mkdir -p "$OUT"
trust="--trust-fingerprint=$(cat "$REPO/docs/vectors/fingerprint.txt")"
if [[ "$only_bad" = 0 ]]; then
  require_adapter librs_core_ext.so build-rs-core-ext.sh
  command -v gamescopectl >/dev/null || { echo 'gamescopectl is required for the window screenshot' >&2; exit 1; }
  rm -f "$OUT/desktop-summary.json" "$OUT/desktop-replay.png" "$OUT/desktop-hosts.png"
  sha="$(python3 -c 'import base64, json, sys; print(json.loads(base64.b64decode(json.load(sys.stdin)["manifest"]))["sha256"])' < "$BUILD/client-pack/manifest.json")"
  mise exec -- node "$REPO/scripts/inspect-pack.mjs" "$BUILD/client-pack/$sha.pck" > "$OUT/pack-files.json"
fi
source "$RS/scripts/lib/quiet.sh"
source "$RS/scripts/lib/gamescope.sh"
QUIET_LOG="$OUT/quiet-lock.jsonl"
: > "$QUIET_LOG"
start="$EPOCHREALTIME"
server_pid=""
cleanup() {
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
  gs_teardown "$OUT/display-letterbox"
  gs_teardown "$OUT/display"
  quiet_release
  quiet_summary "$OUT" "$(python3 - "$start" "$EPOCHREALTIME" <<'PY'
import sys
print(float(sys.argv[2]) - float(sys.argv[1]))
PY
)"
}
trap cleanup EXIT
quiet_acquire shared shell-desktop
start_server() {
  local log="$1"
  shift
  python3 "$REPO/scripts/serve-pack.py" --directory "$BUILD" --port 0 "$@" > "$log" 2>&1 &
  server_pid=$!
  local attempt
  for attempt in {1..100}; do
    base="$(sed -n 's/^pack server: //p' "$log")"
    [[ -n "$base" ]] && return
    kill -0 "$server_pid" 2>/dev/null || { cat "$log"; return 1; }
    sleep 0.1
  done
  echo 'pack server failed to become ready' >&2
  return 1
}
stop_server() {
  kill "$server_pid"
  wait "$server_pid" 2>/dev/null || true
  server_pid=""
}
run_headless() {
  local log="$1" data="$2"
  shift 2
  env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$data" \
    timeout 60 "$EDITOR" --headless --path "$BUILD/shell" -- \
    "--connect=$base" --pack-quit "$@" > "$log" 2>&1
}
run_refusal() {
  local name="$1" reason="$2" pack_gets="$3"
  shift 3
  local rc=0
  rm -rf "$OUT/$name-user-data"
  start_server "$OUT/$name-server.log" "$@"
  env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$OUT/$name-user-data" \
    timeout 60 "$EDITOR" --headless --path "$BUILD/shell" --script "$REPO/tests/assert_hosts_screen.gd" -- \
    "--connect=$base" "$trust" "--expect-hosts-status=$reason" > "$OUT/$name.log" 2>&1 || rc=$?
  stop_server
  [[ "$rc" = 0 ]] || { echo "$name: hosts screen check exited $rc" >&2; cat "$OUT/$name.log"; return 1; }
  grep -Fx "PASS  hosts screen: $reason" "$OUT/$name.log"
  grep -Fx "[shell] refused: $reason" "$OUT/$name.log"
  if grep -E '\[pack-demo\]|\[shell\] (load_resource_pack succeeded|verified pack)|SCRIPT ERROR:' "$OUT/$name.log"; then
    return 1
  fi
  local count
  count="$(grep -Ec 'GET /client-pack/[0-9a-f]{64}\.pck HTTP/.*" 200 ' "$OUT/$name-server.log" || true)"
  [[ "$count" = "$pack_gets" ]] || { cat "$OUT/$name-server.log"; return 1; }
}
# Requiring an HTTP 200 pack response keeps the hash and directory legs from passing on a 404.
run_refusal bad-sha 'sha256 mismatch; pack not loaded' 1 --bad-sha
if [[ "$only_bad" = 1 ]]; then echo '[shell-desktop] bad-sha passed'; exit 0; fi
run_refusal tampered-manifest 'invalid manifest signature' 0 --fixture tampered-manifest
run_refusal out-of-prefix 'PCK path is not allowed: res://outside.txt' 1 --fixture out-of-prefix
rm -rf "$OUT/user-data" "$OUT/approval-user-data" "$OUT/oracle"
mkdir -p "$OUT/oracle"
# Import the oracle's script classes locally while reading the receiver from Scenewire.
oracle_project="$BUILD/desktop-oracle"
rm -rf "$oracle_project"
mkdir -p "$oracle_project"
cp "$RS"/receiver/{project.godot,main.tscn,*.gd} "$oracle_project/"
ln -s "$RS/receiver/ext" "$oracle_project/ext"
oracle_data="$OUT/oracle/user-data"
env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$oracle_data" \
  timeout 300 "$EDITOR" --headless --path "$oracle_project" --import > "$OUT/oracle-import.log" 2>&1
if grep -E 'SCRIPT ERROR:|Parse Error:|Failed to load script' "$OUT/oracle-import.log"; then exit 1; fi
# gs_start reads its readiness log while the compositor starts. Remove old logs
# synchronously so a repeated check cannot mistake the previous run for readiness.
rm -f "$OUT/display/gamescope.log" "$OUT/display-letterbox/gamescope.log"
# Godot can fall back from X11 to Wayland even with --display-driver x11.
# An invalid explicit Wayland socket makes that fail closed instead of using the desktop.
GS_GODOT_ENV=("XDG_DATA_HOME=$oracle_data" "WAYLAND_SOCKET=-1")
# The unchanged receiver is the rendered oracle, with the same editor, display and recording.
start_server "$OUT/server.log"
gs_start 640 360 "$OUT/display"
gs_launch_godot "$GS_DISPLAY" "$EDITOR" "$oracle_project" "$OUT/oracle.log" --resolution 640x360 --max-fps 60 --quit-after 1800 -- \
  "--rs-env=RS_RECEIVER_RECORDING=$RS/protocol/golden-24/inline.rs24" \
  "--rs-env=RS_RECEIVER_OUT=$OUT/oracle/applied.json" \
  --rs-env=RS_RECEIVER_STATE_SEQS=1 --rs-env=RS_RECEIVER_SHOT_SEQS=1
wait "$GS_LAST_GODOT_PID"
GS_GODOT_ENV=("XDG_DATA_HOME=$OUT/user-data" "WAYLAND_SOCKET=-1")
gs_launch_godot "$GS_DISPLAY" "$EDITOR" "$BUILD/shell" "$OUT/desktop.log" --rendering-method mobile --rendering-driver vulkan --resolution 640x360 --max-fps 60 --quit-after 1800 -- \
  "--connect=$base" "$trust" "--pack-shot=$OUT/desktop-replay.png" --pack-quit \
  "--rs-env=RS_RECEIVER_OUT=$OUT/pack/applied.json"
godot_pid="$GS_LAST_GODOT_PID"
for attempt in {1..100}; do
  # Wait for the launcher to exec Godot before reading /proc for ownership proof.
  if tr '\0' '\n' < "/proc/$godot_pid/environ" 2>/dev/null | grep -Fxq "DISPLAY=$GS_DISPLAY"; then break; fi
  kill -0 "$godot_pid" 2>/dev/null || { cat "$OUT/desktop.log"; exit 1; }
  sleep 0.05
done
# The process is alive while replay frames are presented; prove display ownership before it exits.
gs_verify_display_ownership "$GS_DISPLAY" "$GS_PID" "$GS_SID" "$godot_pid" "$OUT/display-ownership.json"
wait "$godot_pid"
GS_GODOT_ENV=("XDG_DATA_HOME=$OUT/approval-user-data" "WAYLAND_SOCKET=-1")
gs_launch_godot "$GS_DISPLAY" "$EDITOR" "$BUILD/shell" "$OUT/first-approval.log" --rendering-method mobile --rendering-driver vulkan --resolution 640x360 --max-fps 60 --quit-after 1800 -- \
  "--connect=$base" --auto-approve-for-test --pack-quit \
  "--rs-env=RS_RECEIVER_OUT=$OUT/first-approval/applied.json"
wait "$GS_LAST_GODOT_PID"
run_headless "$OUT/approved-relaunch.log" "$OUT/approval-user-data" \
  "--rs-env=RS_RECEIVER_OUT=$OUT/approved-relaunch/applied.json"
GS_GODOT_ENV=("XDG_DATA_HOME=$OUT/user-data" "WAYLAND_SOCKET=-1")
gs_launch_godot "$GS_DISPLAY" "$EDITOR" "$BUILD/shell" "$OUT/desktop-hosts.log" \
  --rendering-method mobile --rendering-driver vulkan --resolution 640x360 --max-fps 60 --quit-after 1800 \
  --script "$REPO/tests/assert_hosts_screen.gd" -- \
  "--connect=$base" "$trust" --leave-after-replay "--expect-hosts-status=replay finished" \
  "--hosts-shot=$OUT/desktop-hosts.png" "--rs-env=RS_RECEIVER_OUT=$OUT/hosts-replay/applied.json"
wait "$GS_LAST_GODOT_PID" || { cat "$OUT/desktop-hosts.log" >&2; exit 1; }
grep -Fx 'PASS  hosts screen: replay finished' "$OUT/desktop-hosts.log"
gs_teardown "$OUT/display"
GS_GODOT_ENV=("XDG_DATA_HOME=$OUT/user-data" "WAYLAND_SOCKET=-1")
# A different window aspect must not change the receiver's logical viewport or digest.
rm -f "$OUT/desktop-letterbox.png" "$OUT/desktop-letterbox-viewport.png"
gs_start 960 600 "$OUT/display-letterbox"
gs_launch_godot "$GS_DISPLAY" "$EDITOR" "$BUILD/shell" "$OUT/letterbox.log" --rendering-method mobile --rendering-driver vulkan --resolution 960x600 --max-fps 60 --quit-after 1800 -- \
  "--connect=$base" "$trust" "--pack-shot=$OUT/desktop-letterbox-viewport.png" \
  "--rs-env=RS_RECEIVER_OUT=$OUT/letterbox/applied.json"
# Window stretch bars are outside the viewport texture. Capture the compositor's
# actual output after replay, using only the socket announced by this private runner.
for attempt in {1..200}; do
  [[ -s "$OUT/desktop-letterbox-viewport.png" ]] && break
  kill -0 "$GS_LAST_GODOT_PID" 2>/dev/null || { cat "$OUT/letterbox.log"; exit 1; }
  sleep 0.05
done
[[ -s "$OUT/desktop-letterbox-viewport.png" ]]
private_wayland="$(sed -n "s/.*Running compositor on wayland display '\([^']*\)'.*/\1/p" "$GS_LOG")"
[[ -n "$private_wayland" ]]
env -u DISPLAY -u WAYLAND_DISPLAY GAMESCOPE_WAYLAND_DISPLAY="$private_wayland" \
  timeout 10 gamescopectl screenshot "$OUT/desktop-letterbox.png" > "$OUT/letterbox-capture.log" 2>&1
for attempt in {1..100}; do
  [[ -s "$OUT/desktop-letterbox.png" ]] && break
  sleep 0.05
done
[[ -s "$OUT/desktop-letterbox.png" ]]
wait "$GS_LAST_GODOT_PID"
gs_teardown "$OUT/display-letterbox"
run_headless "$OUT/cache.log" "$OUT/user-data" "$trust" "--rs-env=RS_RECEIVER_OUT=$OUT/cached/applied.json"
# Corrupted on-disk cache must be hashed again, then replaced with a verified download.
cache_file="$(find "$OUT/user-data" -name pack.pck -print -quit)"
[[ -n "$cache_file" ]]
printf 'corrupt' > "$cache_file"
run_headless "$OUT/cache-recovery.log" "$OUT/user-data" "$trust" "--rs-env=RS_RECEIVER_OUT=$OUT/recovered/applied.json"
# The default was exercised by cache.log. Save an override and use the same cached pack.
settings_dir="$OUT/user-data/godot/app_userdata/Couch Client/pack-settings"
mkdir -p "$settings_dir"
printf '%s\n' '{"show_digest":false}' > "$settings_dir/demo.json"
run_headless "$OUT/pack-settings.log" "$OUT/user-data" "$trust" "--rs-env=RS_RECEIVER_OUT=$OUT/pack-settings/applied.json"
stop_server
env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$OUT/pixel-user-data" \
  timeout 60 "$EDITOR" --headless --path "$BUILD/shell" \
  --script "$REPO/tests/check_desktop_pixels.gd" -- "$OUT" > "$OUT/pixels.log" 2>&1 ||
  { cat "$OUT/pixels.log" >&2; exit 1; }
grep -F '[shell-desktop] exact RGB matches:' "$OUT/pixels.log"
python3 - "$OUT" "$base" "${trust#--trust-fingerprint=}" <<'PY'
import hashlib, json, re, struct, sys
from pathlib import Path
out = Path(sys.argv[1])
state = (out / 'oracle/state/seq-1.json').read_bytes()
assert state.endswith(b'\n')
expected = hashlib.sha256(state[:-1]).hexdigest()
protocol = 'render-stream/24'
records = 8
oracle_text = (out / 'oracle.log').read_text()
assert 'SCRIPT ERROR:' not in oracle_text, oracle_text
oracle_errors = re.findall(r'^ERROR:.*', oracle_text, re.M)
rendered = ['desktop', 'letterbox', 'first-approval', 'desktop-hosts']
for name in [*rendered, 'cache', 'cache-recovery', 'approved-relaunch', 'pack-settings']:
    text = (out / (name + '.log')).read_text()
    assert 'SCRIPT ERROR:' not in text, text
    if name in rendered:
        assert re.search(r'Vulkan .* - Forward Mobile - ', text), text
    errors = re.findall(r'^ERROR:.*', text, re.M)
    assert errors == (oracle_errors if name in rendered else []), (name, errors, oracle_errors)
    found = re.findall(r'\[pack-demo\] digest=([0-9a-f]{64}) records=(\d+)', text)
    override = name == 'pack-settings'
    assert found == ([] if override else [(expected, str(records))]), (name, found, expected)
    resolved = re.findall(r'^\[pack-demo\] show_digest=(.+)$', text, re.M)
    assert resolved == ['false' if override else 'true'], (name, resolved)
for name in ['oracle', 'pack', 'letterbox', 'cached', 'recovered', 'first-approval', 'approved-relaunch', 'hosts-replay', 'pack-settings']:
    report = json.loads((out / name / 'applied.json').read_text())
    assert report['status'] == 'ok', (name, report.get('failure'))
    assert report['receiver']['protocol'] == protocol, name
    assert [transaction['seq'] for transaction in report['transactions']] == [1], name
# The initial replay, first-use approval and cache recovery each downloaded once.
gets = re.findall(r'GET /client-pack/[0-9a-f]{64}\.pck ', (out / 'server.log').read_text())
assert len(gets) == 3, gets
first = (out / 'first-approval.log').read_text()
shown = '[shell] awaiting publisher approval: demo'
mounted = '[shell] load_resource_pack succeeded:'
assert first.index(shown) < first.index('[shell] downloading pack') < first.index(mounted) < first.index('[pack-demo]'), first
repeat = (out / 'approved-relaunch.log').read_text()
assert shown not in repeat and '[shell] cache hit' in repeat and mounted in repeat, repeat
assert '[shell] cache hit' in (out / 'cache.log').read_text()
trust_files = list((out / 'approval-user-data').rglob('trust.json'))
assert len(trust_files) == 1, trust_files
approval = json.loads(trust_files[0].read_text())['publishers']['demo']
assert approval['origin'] == sys.argv[2] and approval['fingerprint'] == sys.argv[3], approval
assert 'cached pack sha256 mismatch; downloading again' in (out / 'cache-recovery.log').read_text()
assert (out / 'desktop-replay.png').read_bytes().startswith(b'\x89PNG\r\n\x1a\n')
letterbox = json.loads((out / 'letterbox/applied.json').read_text())['viewport']
assert letterbox['size'] == [640, 360] and letterbox['size_check'] == 'ok', letterbox
assert letterbox['window_size'] == [960, 600], letterbox
assert struct.unpack('>II', (out / 'desktop-letterbox.png').read_bytes()[16:24]) == (960, 600)
hosts_shot = out / 'desktop-hosts.png'
assert hosts_shot.read_bytes().startswith(b'\x89PNG\r\n\x1a\n')
assert struct.unpack('>II', hosts_shot.read_bytes()[16:24]) == (640, 360)
hosts_log = (out / 'desktop-hosts.log').read_text()
assert hosts_log.index('[pack] leaving: replay finished') < hosts_log.index('PASS  hosts screen: replay finished')
legs = ['bad-sha', 'tampered-manifest', 'out-of-prefix', 'receiver-oracle', 'desktop-replay',
        'letterbox', 'cache', 'cache-recovery', 'first-use-approval-and-relaunch', 'return-to-hosts', 'pack-settings']
summary = {'passed': len(legs), 'failed': 0, 'skipped': 0, 'legs': legs, 'digest': expected,
           'protocol': protocol, 'records': records, 'transactions': 1, 'rendered_errors': oracle_errors,
           'hosts_screenshot': hosts_shot.name, 'show_digest': {'default': True, 'saved': False}}
(out / 'desktop-summary.json').write_text(json.dumps(summary, indent=2) + '\n')
print(f'[shell-desktop] {len(legs)}/{len(legs)} passed: {protocol} digest={expected} records={records} transactions=1')
PY
