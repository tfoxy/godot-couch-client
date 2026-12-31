#!/usr/bin/env bash
# Native geometry in all languages. --pictures also renders the widest cases.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
[[ $# == 0 || ( $# == 1 && $1 == --pictures ) ]] || exit 2
bash "$REPO/scripts/lib/ensure-core.sh" ext
require_adapter librs_core_ext.so build-rs-core-ext.sh
out="$REPO/.local/languages/native"
mkdir -p "$out"
dir="$(mktemp -d "$REPO/.local/language-layout.XXXXXX")"
echo "Layout logs in $dir"
project="$dir/project"
editor="$("$REPO/scripts/lib/godot-editor.sh")"
python3 "$REPO/scripts/stage-shell.py" "$RS/receiver" "$project" --layered
cp "$REPO/tests/"{language_layout,session_panel_test}.gd "$REPO/scripts/demo-pack-fields.json" "$project/"
unset DISPLAY WAYLAND_DISPLAY
XDG_DATA_HOME="$dir/data" timeout 45 "$editor" --headless --path "$project" --import >"$dir/import.log" 2>&1
if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$dir/import.log"; then exit 1; fi
mkdir -p "$project/ext/build"
cp "$RS/receiver/ext/"{.gdignore,rs_core.gdextension} "$project/ext/"
cp "$RS/receiver/ext/build/librs_core_ext.so" "$project/ext/build/"
run_language() {
  local tag="$1"
  XDG_DATA_HOME="$dir/$tag" COUCHCLIENT_LANG="$tag" timeout 180 "$editor" --headless --path "$project" \
    --fixed-fps 60 -s res://language_layout.gd >"$dir/$tag.log" 2>&1
}
pids=()
failed=0
wait_all() {
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  pids=()
}
for file in "$REPO"/design/texts/*.json; do
  tag="$(basename "$file" .json)"
  run_language "$tag" &
  pids+=("$!")
  if (( ${#pids[@]} == 3 )); then wait_all; fi
done
wait_all
for file in "$REPO"/design/texts/*.json; do
  log="$dir/$(basename "$file" .json).log"
  if grep -E '^(SCRIPT ERROR:|ERROR:|WARNING:|FAIL)' "$log"; then failed=1; fi
  grep -E '^Glyphs ' "$log" || failed=1
  grep -E '^Layout .* passed, 0 failed$' "$log" || failed=1
done
grep -h '^WIDTH ' "$dir"/*.log >"$out/widths.txt"
awk '$5 > max[$3,$4] {max[$3,$4]=$5; row[$3,$4]=$0} END {for (i in row) print row[i]}' \
  "$out/widths.txt" | sort -k3,4 >"$out/widest.txt"
if [[ ${1:-} != --pictures ]]; then
  # A passing run keeps its logs, not the staged project and the app's data.
  if (( ! failed )); then rm -rf "$dir"/*/; fi
  exit "$failed"
fi

RS_DISPLAY_MODE=gamescope
source "$RS/scripts/lib/gamescope.sh"
trap 'if [[ -n "$GS_RUN_DIR" ]]; then gs_teardown "$GS_RUN_DIR"; fi' EXIT
for size in 1280x720 2400x1080 1080x2400; do
  gs_start "${size%x*}" "${size#*x}" "$dir/display-$size"
  for file in "$REPO"/design/texts/*.json; do
    tag="$(basename "$file" .json)"
    mapfile -t pages < <(awk -v tag="$tag" -v size="$size" \
      '$3 == size && $2 == tag && (tag ~ /^(ja|th|zh-Hans)$/ || FILENAME == ARGV[1]) {print $4}' \
      "$out/widest.txt" "$out/widths.txt" | sort -u)
    if [[ $size == 1280x720 && $tag =~ ^(ja|ko|ru|th|zh-Hans)$ ]]; then pages+=(glyphs); fi
    # These scope labels used to overlap the preset controls in view-only mode.
    if [[ $size == 1280x720 && $tag =~ ^(es-419|fr)$ ]]; then pages+=(view-only); fi
    # The join steps with one warning and with two, in one language of each script.
    if [[ $tag =~ ^(en|ru)$ ]]; then pages+=(steps-connect steps-join steps-join-two); fi
    (( ${#pages[@]} )) || continue
    log="$dir/pictures-$size-$tag.log"
    GS_GODOT_ENV=("XDG_DATA_HOME=$dir/$tag" "COUCHCLIENT_LANG=$tag" "LAYOUT_PICTURES=$out")
    gs_launch_godot "$GS_DISPLAY" "$editor" "$project" "$log" --resolution "$size" \
      --rendering-method gl_compatibility --max-fps 60 --quit-after 1200 -s res://language_layout.gd -- "${pages[@]}"
    wait "$GS_LAST_GODOT_PID" || failed=1
    if grep -E '^(SCRIPT ERROR:|ERROR:|FAIL)' "$log"; then failed=1; fi
    grep -E '^Layout .* passed, 0 failed$' "$log" || failed=1
    for page in "${pages[@]}"; do [[ -s "$out/$tag-$size-$page.png" ]] || failed=1; done
  done
  gs_teardown "$dir/display-$size"
done
exit "$failed"
