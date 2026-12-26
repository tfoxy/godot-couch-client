#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
bash "$REPO/scripts/lib/ensure-core.sh" ext
mkdir -p "$REPO/.local"
dir=$(mktemp -d "$REPO/.local/scan.XXXXXX")
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$dir/project" --layered --debug-checks
cp "$REPO/tests/"scan_*.gd "$dir/project/"
mkdir -p "$dir/project/fixtures"
cp -r "$REPO/core/gdext/fixtures/qr" "$dir/project/fixtures/"
editor="$(cd "$REPO" && mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
export XDG_DATA_HOME="$dir/data"
unset DISPLAY WAYLAND_DISPLAY
timeout 45 "$editor" --headless --path "$dir/project" --import >"$dir/import.log" 2>&1
if grep -E "^(SCRIPT ERROR:|ERROR:|WARNING:)" "$dir/import.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --script res://scan_camera_test.gd \
  2>&1 | tee "$dir/camera.log"
grep -Eq '^Scan camera: [1-9][0-9]* passed, 0 failed' "$dir/camera.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/camera.log"; then exit 1; fi
timeout 60 "$editor" --headless --path "$dir/project" --script res://scan_check_test.gd \
  2>&1 | tee "$dir/check.log"
grep -Eq '^Scan check: [1-9][0-9]* passed, 0 failed' "$dir/check.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/check.log"; then exit 1; fi
timeout 90 "$editor" --headless --path "$dir/project" --script res://scan_screen_test.gd \
  2>&1 | tee "$dir/screen.log"
grep -Eq '^Scan screen: [1-9][0-9]* passed, 0 failed' "$dir/screen.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/screen.log"; then exit 1; fi
# The autoload against the real launch scene; here there is no camera to open.
timeout 40 "$editor" --headless --path "$dir/project" --quit-after 120 -- --camera-check \
  >"$dir/boot.log" 2>&1
grep -Fq '"error":"no camera support"' "$dir/boot.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/boot.log"; then exit 1; fi
for script in shell/scan/{camera,device,camera_check,camera_check_boot,preview,resolver}.gd \
    shell/ui/{scan_screen,hosts_screen}.gd scan_{camera,check,screen}_test.gd; do
  timeout 40 "$editor" --headless --path "$dir/project" --check-only --script "res://$script" \
    >>"$dir/check-only.log" 2>&1 || { cat "$dir/check-only.log"; exit 1; }
done
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/check-only.log"; then exit 1; fi
