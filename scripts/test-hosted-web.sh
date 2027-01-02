#!/usr/bin/env bash
# Exercise the host-served build against a standalone session fixture.
set -euo pipefail
runner="$(realpath "${BASH_SOURCE[0]}")"
cd "$(dirname "$runner")/.."
if [[ ! -v HOSTED_WEB_ADMITTED ]]; then
  exec scripts/heavy.sh test-hosted-web -- env HOSTED_WEB_ADMITTED=1 bash "$runner" "$@"
fi
source scripts/lib/paths.sh
unset VITE_COUCHCLIENT_SESSION_A VITE_COUCHCLIENT_SESSION_B
fixture="${COUCHCLIENT_SESSION_HOST_ROOT:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/../sts2-couch-coop}"
fixture=$(cd "$fixture" && pwd -P)
project="${SESSION_HOST_PROJECT:-$fixture/tests/CouchCoop.Mod.Tests}"
if [[ -z "${SESSION_HOST_DLL:-}" ]]; then
  (cd "$fixture" && mise exec -- dotnet build "$project" -p:CouchCoopBuildToLocalMods=false)
fi
# Sites, browser profiles and logs of one run are removed at its end, so they stay in memory where possible.
scratch=/dev/shm
[[ -w $scratch ]] || { scratch="$PWD/.local"; mkdir -p "$scratch"; }
out=$(mktemp -d "$scratch/couch-hosted.XXXXXX")
[[ $scratch != /dev/shm ]] || export TMPDIR="$out"
RS_DISPLAY_MODE=gamescope
source "$RS/scripts/lib/gamescope.sh"
cleanup() {
  if [[ -n "$GS_RUN_DIR" ]]; then gs_teardown "$GS_RUN_DIR"; fi
  rm -rf "$out"
}
trap cleanup EXIT
scripts/build-hosted-web.sh "$out/site"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=game.local' \
  -addext 'subjectAltName=DNS:game.local,IP:127.0.0.1' -keyout "$out/key.pem" -out "$out/cert.pem" 2>/dev/null
# Linux Firefox needs an X11 display for WebGL 2. Use software GL in a private compositor.
gs_start 1280 800 "$out/display"
env -u WAYLAND_DISPLAY -u WAYLAND_SOCKET GDK_BACKEND=x11 DISPLAY="$GS_DISPLAY" LIBGL_ALWAYS_SOFTWARE=1 \
  TMPDIR="$out" mise exec -- node web/tests/hosted-web.mjs "$out" "$RS" "$fixture" \
  "${SESSION_HOST_DLL:-$project/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll}" "$GS_DISPLAY"
