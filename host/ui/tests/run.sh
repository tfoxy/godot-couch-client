#!/usr/bin/env bash
# Run the same loose or packed dialog and tests with each supported engine.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
engines="${HOST_UI_ENGINES:-${HOST_ENGINES_DIR:-$main/.local/engines}}"
versions=(4.1.1 4.5.1 4.7.2)
if [[ -n "${HOST_UI_ENGINE:-}" ]]; then versions=("$HOST_UI_ENGINE"); fi
python3 "$repo/scripts/check-texts.py" "$repo/host/ui/texts"
mkdir -p "$repo/.local"
work="$(mktemp -d "$repo/.local/host-ui.XXXXXX")"
printf 'Host UI logs: %s\n' "$work"
pack=""
if [[ "${1:-}" == --packed && $# == 2 ]]; then
  pack="$(realpath "$2")"
  [[ -f "$pack" ]] || { echo "Missing pack $pack" >&2; exit 2; }
  shift 2
fi

prepare() {
  local version="$1" project="$work/project-$1" xdg="$work/xdg-$1"
  mkdir -p "$project/tests" "$xdg"/{data,config,cache}
  cat >"$project/project.godot" <<'GODOT'
config_version=5
[rendering]
renderer/rendering_method="gl_compatibility"
GODOT
  if [[ -z "$pack" ]]; then
    mkdir -p "$project/couch_host_ui/icons"
    cp "$repo/host/ui/"*.gd "$repo/host/ui/"*.tscn "$project/couch_host_ui/"
    cp "$repo/host/ui/icons/"*.png "$project/couch_host_ui/icons/"
    cp -r "$repo/host/ui/pages" "$project/couch_host_ui/"
    cp -r "$repo/host/ui/texts" "$project/couch_host_ui/"
  else
    cp "$repo/host/ui/tests/mount.gd" "$project/tests/"
  fi
  cp "$repo/host/ui/tests/ui.gd" "$repo/host/ui/tests/players.gd" "$repo/host/ui/tests/pages.gd" "$repo/host/ui/tests/languages.gd" "$project/tests/"
  cp -r "$repo/host/ui/tests/examples" "$project/tests/"
  [[ -x "$engines/$version/godot" ]] || { echo "missing engine $engines/$version/godot" >&2; return 2; }
}

run_engine() {
  local version="$1" xdg="$work/xdg-$1"
  shift
  env -u DISPLAY -u WAYLAND_DISPLAY XDG_DATA_HOME="$xdg/data" XDG_CONFIG_HOME="$xdg/config" \
    XDG_CACHE_HOME="$xdg/cache" timeout "${HOST_UI_RUN_TIMEOUT:-360}" "$engines/$version/godot" --headless \
    --path "$work/project-$version" "$@"
}

check_engine() {
  local version="$1" project="$work/project-$1" script log
  local scripts=("$project/couch_host_ui/"*.gd "$project/couch_host_ui/pages/"*.gd "$project/tests/ui.gd" "$project/tests/players.gd" "$project/tests/pages.gd" "$project/tests/languages.gd")
  local run_args=(-s res://tests/ui.gd)
  if [[ -n "$pack" ]]; then
    scripts=("$project/tests/mount.gd")
    run_args=(-s res://tests/mount.gd -- "$pack")
  fi
  for script in "${scripts[@]}"; do
    local relative="${script#"$project/"}"
    log="$work/$version-${relative//\//-}-parse.log"
    run_engine "$version" --check-only -s "res://${script#"$project/"}" >"$log" 2>&1 || return 1
    if rg '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$log"; then return 1; fi
  done
  log="$work/$version-test.log"
  run_engine "$version" "${run_args[@]}" >"$log" 2>&1 || return 1
  # Rejection checks log only these exact warnings, once for each malformed input.
  local warnings=(
    "WARNING: Host dialog: wrong type at networks.entries[0].recommended"
    "WARNING: Host dialog: wrong type at networks.entries"
    "WARNING: Host dialog: wrong type at players.people[0].devices"
    "WARNING: Host dialog: wrong type at notices"
    "WARNING: Host dialog: wrong type at help[0]"
    "WARNING: Host dialog: wrong type at help[0].title"
    "WARNING: Host dialog: wrong type at help[0].text"
    "WARNING: Host dialog: wrong type at textures.done"
    "WARNING: Host dialog: wrong type at mods.entries[0].on"
    "WARNING: Host dialog: wrong type at couch_play.mode"
  )
  local counts=(1 4 4 4 1 1 1 1 1 1)
  local warning_args=() i actual
  for i in "${!warnings[@]}"; do
    warning_args+=(-e "${warnings[$i]}")
    actual="$(rg -Fxc "${warnings[$i]}" "$log" || true)"
    if [[ "$actual" != "${counts[$i]}" ]]; then
      echo "Expected ${counts[$i]} occurrences of ${warnings[$i]}, got ${actual:-0}"
      return 1
    fi
  done
  if rg '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$log" | rg -Fvx "${warning_args[@]}"; then
    return 1
  fi
  rg -q '^RESULT [0-9]+ passed, 0 failed, 0 skipped$' "$log"
}

if [[ "${1:-}" == --pictures && $# == 2 && -z "$pack" ]]; then
  out="$(realpath -m "$2")"
  mkdir -p "$out"
  version="${HOST_UI_ENGINE:-4.5.1}"
  prepare "$version"
  source "$repo/scripts/lib/paths.sh"
  RS_DISPLAY_MODE=gamescope
  source "$RS/scripts/lib/gamescope.sh"
  trap 'if [[ -n "$GS_RUN_DIR" ]]; then gs_teardown "$GS_RUN_DIR"; fi' EXIT
  xdg="$work/xdg-$version"
  GS_GODOT_ENV=("XDG_DATA_HOME=$xdg/data" "XDG_CONFIG_HOME=$xdg/config" "XDG_CACHE_HOME=$xdg/cache")
  read -r -a picture_sizes <<< "${HOST_UI_PICTURE_SIZES:-1920x1080 1680x1260 1728x1080 2580x1080}"
  read -r -a picture_kinds <<< "${HOST_UI_PICTURE_KINDS:-first networks ways players phone-joined textures mods solo help}"
  read -r -a picture_languages <<< "${HOST_UI_PICTURE_LANGUAGES:-en}"
  read -r -a picture_looks <<< "${HOST_UI_PICTURE_LOOKS:-default sample}"
  for size in "${picture_sizes[@]}"; do
    width="${size%x*}" height="${size#*x}"
    gs_start "$width" "$height" "$work/display-$size"
    for look in "${picture_looks[@]}"; do
      for kind in "${picture_kinds[@]}"; do
      for language in "${picture_languages[@]}"; do
        name="$kind-$look-$size"
        if [[ "$language" != en ]]; then name="$name-$language"; fi
        gs_launch_godot "$GS_DISPLAY" "$engines/$version/godot" "$work/project-$version" "$work/picture-$name.log" \
          --rendering-method gl_compatibility --resolution "$size" --max-fps 60 --quit-after 600 \
          -s res://tests/ui.gd -- --picture "$out/$name.png" "$width" "$height" "$kind" "$look" "$language"
        wait "$GS_LAST_GODOT_PID" || { cat "$work/picture-$name.log"; exit 1; }
        cat "$work/picture-$name.log"
        [[ -s "$out/$name.png" ]] || exit 1
      done
      done
    done
    gs_teardown "$work/display-$size"
  done
  exit 0
elif [[ $# != 0 ]]; then
  echo "usage: $0 [--pictures DIR | --packed FILE]" >&2
  exit 2
fi

pids=()
for version in "${versions[@]}"; do
  prepare "$version"
  check_engine "$version" >"$work/$version-run.log" 2>&1 &
  pids+=("$!")
done
failures=0
printf '%-8s %s\n' engine result
for index in "${!versions[@]}"; do
  version="${versions[$index]}"
  if wait "${pids[$index]}"; then
    printf '%-8s %s\n' "$version" "$(rg '^RESULT ' "$work/$version-test.log")"
  else
    printf '%-8s FAIL\n' "$version"
    for log in "$work/$version-"*.log; do
      if [[ -s "$log" ]]; then tail -n 20 "$log"; fi
    done
    failures=$((failures + 1))
  fi
done
printf '%d engine legs passed, %d failed\n' "$((${#versions[@]} - failures))" "$failures"
[[ $failures == 0 ]]
