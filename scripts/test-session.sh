#!/usr/bin/env bash
# Exercise both installed receivers with the standalone session host.
set -euo pipefail
if [[ $# != 2 || $1 != --through || ! $2 =~ ^(C|B|A)$ ]]; then
  echo "usage: scripts/test-session.sh --through C|B|A" >&2
  exit 2
fi
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
cd "$REPO"
mkdir -p .local
out=$(mktemp -d "$REPO/.local/session-check.XXXXXX")
echo "Session logs $out"
host="${COUCHCLIENT_SESSION_HOST_ROOT:-$SCENEWIRE/../sts2-couch-coop}"
export COUCHCLIENT_SESSION_HOST_ROOT="$host"
export SESSION_HOST_PROJECT="$host/tests/CouchCoop.Mod.Tests"
unset SESSION_HOST_DLL
for repo in "$REPO" "$SCENEWIRE" "$host"; do
  revision=$(git -C "$repo" rev-parse HEAD)
  printf '%s %s\n' "$repo" "$revision"
done
run_session_check() {
  local platform=$1
  "scripts/test-session-$platform.sh" 2>&1 | tee "$out/$platform.log"
  if grep -Ei '^[[:space:]]*(\[)?skip(ped)?([]:[:space:]]|$)|[1-9][0-9]* skipped([[:space:]]|$)' "$out/$platform.log"; then
    echo "Skipped $platform checks" >&2
    exit 1
  fi
}
require_http() {
  local log=$1 pattern=$2
  if [[ $(grep -Ec "^HTTP $pattern$" "$out/$log.log") != 1 ]]; then
    echo "Missing or duplicate HTTP evidence in $log.log for $pattern" >&2
    exit 1
  fi
}
python3 scripts/lib/test_session_http.py
# Exercise the baseline even if the caller opted into a higher layer.
unset COUCHCLIENT_SESSION_A VITE_COUCHCLIENT_SESSION_A COUCHCOOP_SESSION_A SESSION_PREDICTION SESSION_REQUIRE_PREDICTION
unset COUCHCLIENT_SESSION_B VITE_COUCHCLIENT_SESSION_B COUCHCOOP_SESSION_B
run_session_check native
for size in 1280x720 2400x1080 1080x2400; do
  grep -Eq "^$size late=(True|False) checks=[1-9][0-9]* receipts=[1-9][0-9]* packs=0$" "$out/native.log" || {
    echo "Missing native playback evidence for $size" >&2
    exit 1
  }
done
require_http native 'C native 1280x720 checks=[1-9][0-9]* receipts=4 balanced=1 predictors=0 packs=0'
run_session_check web
grep -Eq '^Web session: [1-9][0-9]* joins, [1-9][0-9]* submissions, [1-9][0-9]* denial, [1-9][0-9]* inputs, [1-9][0-9]* relay requests, 0 pack or host application requests$' "$out/web.log" || {
  echo "Missing browser playback evidence" >&2
  exit 1
}
require_http web 'C web 1280x720 joins=3 submissions=2 deniedRequests=0 balanced=1 predictors=0 packs=0'
echo "Layer C passed on native and web over HTTPS and HTTP"
SESSION_JOINT_WEB_DIST="$REPO/web/dist" run_session_check joint
if [[ $(grep -c '^Joint session:' "$out/joint.log") != 1 ]] ||
    ! grep -Fxq 'Joint session: pairs=6 events=5 six=1 layers=2' "$out/joint.log"; then
  echo "Missing, incomplete or duplicate joint session evidence" >&2
  exit 1
fi
if [[ $2 != C ]]; then
  if [[ $2 == A ]]; then
    export SESSION_REQUIRE_PREDICTION=1
  fi
  run_session_check movement
  grep -Fxq 'Layer B movement: 3 native, 3 web, 6 drags, 6 releases, 0 packs' "$out/movement.log" || {
    echo "Missing movement, release or pack evidence" >&2
    exit 1
  }
  for platform in native web; do
    require_http movement "B $platform 1280x720 receipts=1 drags=1 releases=1 predictors=0 packs=0"
  done
  echo "Layer B passed on native and web over HTTPS and HTTP"
fi

if [[ $2 == A ]]; then
  export SESSION_PREDICTION=1
  unset SESSION_MOVEMENT_WEB_DIST
  scripts/test-session-movement.sh 2>&1 | tee "$out/prediction.log"
  grep -Fxq 'Layer A movement: 3 native, 3 web, 6 drags, 6 releases, 0 packs' "$out/prediction.log"
  echo "Layer A passed on native and web"
fi
