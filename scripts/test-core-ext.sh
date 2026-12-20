#!/usr/bin/env bash
# Replay the shared core vectors through the native Godot extension.
set -euo pipefail
ulimit -c 0
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
library="$repo/shell/core_ext/build/libcouch_core_ext.so"
if [[ ! -f "$library" ]]; then
  "$repo/scripts/build-core-ext.sh"
fi
editor="$(cd "$repo" && mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
mkdir -p "$repo/.local"
scratch="$(mktemp -d "$repo/.local/core-ext.XXXXXX")"
project="$scratch/project"
mkdir -p "$project"/{.godot,core_ext/build,tests,docs/vectors}
sed '/^run\/main_scene=/d' "$repo/shell/project.godot" > "$project/project.godot"
cp "$repo/shell/core_ext/couch_core.gdextension" "$project/core_ext/"
cp "$library" "$project/core_ext/build/"
# Load the extension during engine initialization, before the editor scans new resources.
printf 'res://core_ext/couch_core.gdextension\n' > "$project/.godot/extension_list.cfg"
cp "$repo/tests/core_ext_vectors.gd" "$project/tests/"
cp -R "$repo/docs/vectors/core" "$project/docs/vectors/"
cp "$repo/docs/vectors/"{settings,settings-3}.json "$project/docs/vectors/"
echo "CouchCore logs: $scratch"
export XDG_DATA_HOME="$scratch/user-data"
unset DISPLAY WAYLAND_DISPLAY
run() {
  local log="$1"
  shift
  timeout 60 "$editor" --headless --path "$project" "$@" 2>&1 | tee "$scratch/$log.log"
  ! grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$scratch/$log.log"
}
run import --import
run parse --check-only -s res://tests/core_ext_vectors.gd
run vectors -s res://tests/core_ext_vectors.gd
