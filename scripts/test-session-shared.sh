#!/usr/bin/env bash
# Exercise two installed layer C clients through independent relays on one capture,
# then measure that capture with 1, 2, 4 and 8 direct null receivers in both orders.
# --connections-only skips timing. --inject pause and --inject stop should each
# exit unsuccessfully with two failed comparisons for the native receiver.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
cd "$REPO"
# Both suites stage the same installed clients and capture with a private certificate.
prepare_session() {
  local fixture=$1
  unset DISPLAY WAYLAND_DISPLAY GAMESCOPE_WAYLAND_DISPLAY COUCHCOOP_SESSION_WEBTRANSPORT
  ulimit -c 0
  umask 077
  host="${SESSION_HOST_PROJECT:-${COUCHCLIENT_SESSION_HOST_ROOT:-$SCENEWIRE/../sts2-couch-coop}/tests/CouchCoop.Mod.Tests}"
  assembly="${SESSION_HOST_DLL:-$host/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll}"
  [[ -f "$assembly" ]] || { echo "Build the session host first or set SESSION_HOST_DLL ($assembly missing)" >&2; exit 1; }
  editor="$("$REPO/scripts/lib/godot-editor.sh")"
  require_adapter librs_core_ext.so build-rs-core-ext.sh
  mkdir -p .local
  out=$(mktemp -d "$REPO/.local/session-$fixture.XXXXXX")
  echo "${fixture^} evidence $out"
  trap 'rm -f "$out/key.pem" "$out/authority.key" "$out"/*/hub/{live*-token,resources.jsonl,*.token}' EXIT
  export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
}

stage_session() {
  local fixture=$1 dist=$2 out=$3 editor=$4 project="$3/project"
  [[ -d web/node_modules ]] || mise exec -- pnpm --dir web install --offline --frozen-lockfile
  if [[ -z "$dist" ]]; then
    bash scripts/lib/ensure-core.sh wasm
    mise exec -- pnpm --dir web run build --outDir "$out/dist"
  fi
  bash scripts/lib/ensure-core.sh ext
  mkdir -p "$out/scene/.godot"
  echo 'list=[]' >"$out/scene/.godot/global_script_class_cache.cfg"
  cp "$RS"/fixtures/capture-scale/{loader.gd,scale.tscn,project.godot} "$out/scene/"
  cp tests/session_shared_capture.gd "$out/scene/scale.gd"
  python3 scripts/stage-shell.py "$RS/receiver" "$project" --layered
  mkdir -p "$project/ext/build"
  cp "$RS/receiver/ext/"{.gdignore,rs_core.gdextension} "$project/ext/"
  cp "$RS/receiver/ext/build/librs_core_ext.so" "$project/ext/build/"
  cp tests/session_shared_native.gd "$project/"
  if [[ $fixture == joint ]]; then
    cp tests/session_joint_native.gd tests/predictor_replay.gd "$project/"
  fi
  export XDG_DATA_HOME="$out/data"
  {
    timeout 60 "$editor" --headless --path "$project" --import
    timeout 30 "$editor" --headless --path "$project" --check-only --script "res://session_${fixture}_native.gd"
    timeout 30 "$editor" --headless --path "$out/scene" --check-only --script res://scale.gd
  } >"$out/import.log" 2>&1
  if grep -A3 -E '^(SCRIPT ERROR:|ERROR:|WARNING:)' "$out/import.log"; then exit 1; fi
  local trust=test.crt
  local -a issuer=()
  if [[ $fixture == joint ]]; then
    # The sound track requires a leaf signed by the trusted authority.
    trust=authority.crt
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Joint fixture authority' \
      -keyout "$out/authority.key" -out "$project/$trust" 2>/dev/null
    issuer=(-CA "$project/$trust" -CAkey "$out/authority.key" -addext 'basicConstraints=critical,CA:FALSE')
  fi
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' "${issuer[@]}" \
    -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' -keyout "$out/key.pem" -out "$project/test.crt" 2>/dev/null
  printf '\n[network]\ntls/certificate_bundle_override="res://%s"\n' "$trust" >>"$project/project.godot"
}

if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return; fi
if [[ ${SESSION_SHARED_ADMITTED:-} != 1 ]]; then
  SESSION_SHARED_ADMITTED=1 exec scripts/heavy.sh session-shared --cpu 3-6 -- "$REPO/scripts/test-session-shared.sh" "$@"
fi
export COUCHCOOP_SESSION_B=0
prepare_session shared
stage_session shared "${SESSION_SHARED_WEB_DIST:-}" "$out" "$editor"
mise exec -- python3 -I tests/session_shared.py "$editor" "$out" "$RS" "$assembly" \
  "${SESSION_SHARED_WEB_DIST:-$out/dist}" "$@" 2>&1 | tee "$out/result.log"
