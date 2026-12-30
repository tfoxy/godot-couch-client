#!/usr/bin/env bash
# Exercise groups of installed clients on the same host view or seat.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/test-session-shared.sh"

stage_joint() {
  local dist=$1 out=$2 editor=$3 layers=$4
  stage_session joint "$dist" "$out" "$editor"
  if [[ $layers == 1 ]]; then
    local replay=("$SESSION_PREDICTOR_WASM" "$SESSION_PREDICTOR_REPLAY")
    timeout 60 "$editor" --headless --path "$out/project" --script res://predictor_replay.gd -- "${replay[@]}" | tee "$out/native-replay.log"
    timeout 60 mise exec -- node web/tests/predictor-replay.mjs "${replay[@]}" | tee "$out/web-replay.log"
    grep -Eq '^NATIVE_REPLAY [1-9][0-9]* ' "$out/native-replay.log"
    grep -Eq '^WEB_REPLAY [1-9][0-9]* ' "$out/web-replay.log"
  fi
}
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return; fi

usage() {
  echo "usage: $0 [pairs|events|six|layers]... | --inject stop|release" >&2
  exit 2
}

parts=(pairs events six layers)
inject=()
if [[ $# == 0 ]]; then
  set -- "${parts[@]}"
elif [[ $1 == --inject ]]; then
  [[ $# == 2 && $2 =~ ^(stop|release)$ ]] || usage
  inject=("$@")
  set -- events
fi
declare -A selected=() jobs=()
for part in "$@"; do
  case "$part" in
    pairs|events|six|layers) selected[$part]=1 ;;
    *) usage ;;
  esac
done
if [[ -v selected[layers] ]]; then
  : "${SESSION_PREDICTOR_WASM:?Set the path to the compiled guest}"
  : "${SESSION_PREDICTOR_REPLAY:?Set the path to its replay JSON}"
  for file in "$SESSION_PREDICTOR_WASM" "$SESSION_PREDICTOR_REPLAY"; do
    [[ -s "$file" ]] || { echo "Missing or empty predictor input $file" >&2; exit 1; }
  done
  SESSION_PREDICTOR_DIGEST=$(sha256sum "$SESSION_PREDICTOR_WASM" | cut -d' ' -f1)
  export SESSION_PREDICTOR_DIGEST
fi
unset COUCHCLIENT_SESSION_{A,B} VITE_COUCHCLIENT_SESSION_{A,B} COUCHCOOP_SESSION_A COUCHCOOP_AUDIO COUCHCLIENT_AUDIO
prepare_session joint
scripts/heavy.sh session-joint-stage --cpu 3-6 -- bash -c 'source scripts/test-session-joint.sh; stage_joint "$@"' \
  stage "${SESSION_JOINT_WEB_DIST:-}" "$out" "$editor" "${selected[layers]:-0}"

export COUCHCOOP_SESSION_B=1 COUCHCOOP_SAVE_BACKUPS=off COUCHCOOP_SESSION_WEBTRANSPORT=off
export COUCHCOOP_SESSION_HOST_BIND=127.0.0.1
# Each part owns disjoint case folders. Only the staged clients and capture are shared.
for part in "${parts[@]}"; do
  [[ -v selected[$part] ]] || continue
  XDG_DATA_HOME="$out/data-$part" scripts/heavy.sh "session-joint-$part" --cpu 3-6 -- \
    mise exec -- python3 -I tests/session_joint.py "$editor" "$out" "$RS" "$assembly" \
    "${SESSION_JOINT_WEB_DIST:-$out/dist}" "$part" "${inject[@]}" >"$out/$part.log" 2>&1 &
  jobs[$part]=$!
done

# Reap every job before removing keys, even if the first comparison failed.
status=0
summary="Joint session:"
for part in "${parts[@]}"; do
  [[ -v jobs[$part] ]] || continue
  wait "${jobs[$part]}" || status=$?
  cat "$out/$part.log" | tee -a "$out/result.log"
  summary+=" $part=$(grep -Ec ' PASS( |$)' "$out/$part.log" || true)"
done
if (( status )); then exit "$status"; fi
echo "$summary" | tee -a "$out/result.log"
