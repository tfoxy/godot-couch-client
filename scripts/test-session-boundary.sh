#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
bash "$REPO/scripts/lib/ensure-core.sh" ext
[[ ${1:-} == --picker-only ]] || require_adapter librs_core_ext.so build-rs-core-ext.sh
mkdir -p "$REPO/.local"
dir=$(mktemp -d "$REPO/.local/session-boundary.XXXXXX")
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$dir/project" --layered
cp "$REPO/tests/"{announce_test,connection_test,session_boundary_test,join_steps_test,session_movement_native,session_panel_test,session_settings_test,session_picker_test,session_players_test,session_recovery_test,session_profile_test,session_sound_test,session_transport_test,extension_fixture,theme_test,locale_test}.gd \
  "$REPO/design/"{tokens,icons,locale-cases,number-cases}.json "$REPO/docs/vectors/net/"{announce,verdicts}.json \
  "$REPO/docs/vectors/session/join-steps.json" "$dir/project/"
editor="$("$REPO/scripts/lib/godot-editor.sh")"
export XDG_DATA_HOME="$dir/data"
export COUCHCLIENT_LANG=en
unset DISPLAY WAYLAND_DISPLAY
timeout 45 "$editor" --headless --path "$dir/project" --import >"$dir/import.log" 2>&1
if grep -E "^(SCRIPT ERROR:|ERROR:|WARNING:)" "$dir/import.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --script res://theme_test.gd \
  2>&1 | tee "$dir/theme.log"
grep -Eq '^Theme: [1-9][0-9]* passed, 0 failed' "$dir/theme.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/theme.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --script res://locale_test.gd \
  2>&1 | tee "$dir/locale.log"
grep -Eq '^Native locale: [1-9][0-9]* passed, 0 failed' "$dir/locale.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/locale.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --script res://join_steps_test.gd \
  2>&1 | tee "$dir/join-steps.log"
grep -Eq '^Join steps: [1-9][0-9]* passed, 0 failed' "$dir/join-steps.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/join-steps.log"; then exit 1; fi
if [[ ${1:-} != --picker-only ]]; then
  python3 "$REPO/tests/session_scan.py" "$REPO"
  timeout 120 "$editor" --headless --path "$dir/project" --script res://session_panel_test.gd \
    2>&1 | tee "$dir/panel.log"
  grep -Eq '^Session panel: [1-9][0-9]* passed, 0 failed' "$dir/panel.log"
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/panel.log"; then exit 1; fi
  timeout 40 "$editor" --headless --path "$dir/project" --script res://session_profile_test.gd \
    2>&1 | tee "$dir/profile.log"
  grep -Eq '^PROFILE_OK [1-9][0-9]*$' "$dir/profile.log"
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/profile.log"; then exit 1; fi
  python3 "$REPO/tests/session_boundary.py" "$editor" "$dir" 2>&1 | tee "$dir/result.log"
  grep -Eq '^Session boundary: [1-9][0-9]* passed, 0 failed' "$dir/result.log"
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/result.log"; then exit 1; fi
fi
for script in shell/storage/player_settings.gd shell/session/{host,polled_downloads,view,attempt,way_back,player_rows,player_selection,panel,panel_memory,profile_fields,setting_row}.gd session_settings_test.gd shell/session/entry.gd shell/net/announcements.gd shell/net/multicast_lock.gd shell/net/connection_check.gd shell/net/discovery.gd shell/net/host_messages.gd shell/net/trouble_report.gd shell/ui/connection_help.gd shell/ui/join_steps.gd join_steps_test.gd announce_test.gd connection_test.gd session_movement_native.gd session_picker_test.gd session_players_test.gd session_recovery_test.gd session_panel_test.gd session_sound_test.gd session_transport_test.gd extension_fixture.gd theme_test.gd; do
  timeout 40 "$editor" --headless --path "$dir/project" --check-only --script "res://$script" \
    >>"$dir/check-only.log" 2>&1 || { cat "$dir/check-only.log"; exit 1; }
done
# A Scenewire whose track plays over WebTransport alone still gives a session that compiles.
wrapper="$dir/project/shell/render_stream/rs_audio_track.gd"
cp "$wrapper" "$dir/rs_audio_track.gd"
sed -i '/^func open_websocket(/,/^$/d' "$wrapper"
if cmp -s "$wrapper" "$dir/rs_audio_track.gd"; then echo "The track has no open_websocket to leave out" >&2; exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --check-only --script res://shell/session/sound.gd \
  >"$dir/older-track.log" 2>&1 || { cat "$dir/older-track.log"; exit 1; }
cp "$dir/rs_audio_track.gd" "$wrapper"
timeout 40 "$editor" --headless --path "$dir/project" --script res://announce_test.gd \
  2>&1 | tee "$dir/announce.log"
grep -Eq '^Discovery messages: [1-9][0-9]* passed, 0 failed' "$dir/announce.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/announce.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --script res://connection_test.gd \
  2>&1 | tee "$dir/connection.log"
grep -Eq '^Connection check: [1-9][0-9]* passed, 0 failed' "$dir/connection.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/connection.log"; then exit 1; fi
XDG_DATA_HOME="$dir/settings-data" timeout 40 "$editor" --headless --path "$dir/project" --script res://session_settings_test.gd \
  2>&1 | tee "$dir/settings.log"
grep -Eq '^Session settings: [1-9][0-9]* passed, 0 failed' "$dir/settings.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/settings.log"; then exit 1; fi
timeout 40 "$editor" --headless --path "$dir/project" --script res://session_picker_test.gd \
  2>&1 | tee "$dir/picker.log"
grep -Eq '^Native session picker: [1-9][0-9]* passed, 0 failed' "$dir/picker.log"
XDG_DATA_HOME="$dir/players-data" timeout 60 "$editor" --headless --path "$dir/project" --script res://session_players_test.gd \
  2>&1 | tee "$dir/players.log"
grep -Eq '^Session players: [1-9][0-9]* passed, 0 failed' "$dir/players.log"
XDG_DATA_HOME="$dir/recovery-data" timeout 60 "$editor" --headless --path "$dir/project" --script res://session_recovery_test.gd \
  2>&1 | tee "$dir/recovery.log"
grep -Eq '^Session recovery: [1-9][0-9]* passed, 0 failed' "$dir/recovery.log"
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/check-only.log" "$dir/picker.log" "$dir/players.log" "$dir/recovery.log"; then exit 1; fi
if [[ ${1:-} != --picker-only ]]; then
  # Installed last, as in a build: the suites above run without the adapter library.
  mkdir -p "$dir/project/ext/build"
  cp "$RS/receiver/ext/"{.gdignore,rs_core.gdextension} "$dir/project/ext/"
  cp "$RS/receiver/ext/build/librs_core_ext.so" "$dir/project/ext/build/"
  timeout 90 "$editor" --headless --path "$dir/project" --script res://session_transport_test.gd \
    2>&1 | tee "$dir/transport.log"
  grep -Eq '^Session transport: [1-9][0-9]* passed, 0 failed' "$dir/transport.log"
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/transport.log"; then exit 1; fi
  timeout 90 "$editor" --headless --path "$dir/project" --script res://session_sound_test.gd \
    2>&1 | tee "$dir/sound.log"
  grep -Eq '^Session sound: [1-9][0-9]* passed, 0 failed' "$dir/sound.log"
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/sound.log"; then exit 1; fi
fi
