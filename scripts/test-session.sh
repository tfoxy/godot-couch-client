#!/usr/bin/env bash
# Exercise both installed receivers with the standalone session host.
set -euo pipefail
if [[ $# != 2 || $1 != --through || $2 != C ]]; then
  echo "usage: scripts/test-session.sh --through C" >&2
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
run_session_check native
for size in 1280x720 2400x1080 1080x2400; do
  grep -Eq "^$size late=(True|False) checks=[1-9][0-9]* receipts=[1-9][0-9]* packs=0$" "$out/native.log" || {
    echo "Missing native playback evidence for $size" >&2
    exit 1
  }
done
run_session_check web
grep -Eq '^Web session: [1-9][0-9]* joins, [1-9][0-9]* submissions, [1-9][0-9]* denial, [1-9][0-9]* inputs, [1-9][0-9]* relay requests, 0 pack or host application requests$' "$out/web.log" || {
  echo "Missing browser playback evidence" >&2
  exit 1
}
echo "Layer C passed on native and web"
