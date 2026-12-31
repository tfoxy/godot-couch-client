#!/usr/bin/env bash
# Exercise the network modules on their own in an isolated headless Godot project.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
mkdir -p "$repo/.local"
scratch="$(mktemp -d "$repo/.local/host-network.XXXXXX")"
project="$scratch/project"
mkdir -p "$project/net" "$project/shell/ui" "$project/tests"
cp "$repo/shell/"{project.godot,export_presets.cfg} "$project/"
cp "$repo"/shell/net/*.gd "$project/net/"
cp "$repo/shell/ui/"{texts,text_catalogues}.gd "$project/shell/ui/"
for module in discovery announcements saved_hosts host_links address_race; do
  cp "$repo/tests/${module}_test.gd" "$project/tests/"
done
cp "$repo/docs/vectors/session/"{links,scan-links}.json "$project/tests/"
echo "Host network logs: $scratch"
cd "$repo"
editor="$(scripts/lib/godot-editor.sh)"
export XDG_DATA_HOME="$scratch/user-data"
export COUCHCLIENT_LANG=en
unset DISPLAY WAYLAND_DISPLAY
godot=("$editor" --headless --path "$project")

run() {
  local log="$1"
  shift
  local status=0
  timeout --kill-after=2s 20s "$@" > "$scratch/$log.log" 2>&1 || status=$?
  cat "$scratch/$log.log"
  [[ "$status" == 0 ]] && ! rg -q '^((SCRIPT ERROR|ERROR|WARNING):|Unicode parsing error)' "$scratch/$log.log"
}

failures=0
for script in "$project"/net/*.gd; do
  name="$(basename "$script" .gd)"
  if ! run "$name-parse" "${godot[@]}" --check-only -s "res://net/$name.gd"; then
    failures=$((failures + 1))
  fi
done
for module in discovery announcements saved_hosts host_links address_race; do
  if ! run "$module-test-parse" "${godot[@]}" --check-only -s "res://tests/${module}_test.gd"; then
    failures=$((failures + 1))
  elif ! run "$module-test" "${godot[@]}" -s "res://tests/${module}_test.gd"; then
    failures=$((failures + 1))
  fi
done

# Keep stdout in a pipe so the limit applies to files Godot writes, not the test log.
if ! run saved-hosts-limited env XDG_DATA_HOME="$scratch/limited-user-data" python3 -c '
import resource
import signal
import subprocess
import sys

def limit_file_size():
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (100, 100))

result = subprocess.run(sys.argv[1:], preexec_fn=limit_file_size,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
sys.stdout.buffer.write(result.stdout)
sys.exit(result.returncode)
' "${godot[@]}" -s res://tests/saved_hosts_test.gd -- --limited-write; then
  failures=$((failures + 1))
fi

[[ "$failures" == 0 ]]
