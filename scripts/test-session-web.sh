#!/usr/bin/env bash
# Rehearse the production site, then use it against a standalone session fixture.
set -euo pipefail
runner="$(realpath "${BASH_SOURCE[0]}")"
cd "$(dirname "$runner")/.."
if [[ $# == 0 || ( $# == 1 && $1 == --http-unbound ) ]]; then
  if [[ ! -v SESSION_WEB_ADMITTED ]]; then
    exec scripts/heavy.sh session-web -- env SESSION_WEB_ADMITTED=1 bash "$runner" "$@"
  fi
  source scripts/lib/paths.sh
  [[ -d web/node_modules ]] || mise exec -- pnpm --dir web install --frozen-lockfile
  bash scripts/lib/ensure-core.sh wasm
  mise exec -- pnpm --dir web build
elif [[ $# != 1 || "$1" != --distribution-only ]]; then
  echo "usage: $0 [--distribution-only|--http-unbound]" >&2
  exit 2
fi
scripts/prepare-web.sh --from-dist
# Sites, browser profiles and logs of one run are removed at its end, so they stay in memory where possible.
scratch=/dev/shm
[[ -w $scratch ]] || { scratch="$PWD/.local"; mkdir -p "$scratch"; }
out=$(mktemp -d "$scratch/couch-session.XXXXXX")
[[ $scratch != /dev/shm ]] || export TMPDIR="$out"
trap 'rm -rf "$out"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
  -keyout "$out/key.pem" -out "$out/cert.pem" 2>/dev/null
if [[ ${1:-} != --http-unbound ]]; then
  # Stage a second release through the production inventory and worker generator.
  mkdir -p "$out/next"/{scripts,web}
  cp scripts/prepare-web.{py,sh} "$out/next/scripts/"
  cp -R web/{deploy,dist} "$out/next/web/"
  mise exec -- node web/tests/next-release.mjs "$out/next/web/dist"
  "$out/next/scripts/prepare-web.sh" --from-dist
  mv "$out/next/build/web" "$out/release"
  "$out/next/scripts/prepare-web.sh" --from-dist --recovery
  mv "$out/next/build/web" "$out/recovery"
  # Stage the same application with only its response headers changed.
  printf '  X-Release: updated\n' >> "$out/next/web/deploy/_headers"
  "$out/next/scripts/prepare-web.sh" --from-dist
  mv "$out/next/build/web" "$out/headers"
  TMPDIR="$out" timeout 115s mise exec -- node web/tests/session-distribution.mjs "$out" "$PWD/build/web"
  if [[ $# != 0 ]]; then exit 0; fi
fi

# Exercise the default client against a host that offers only live view.
export COUCHCOOP_SESSION_B=0
SESSION_HTTP_IPV4=$(python3 scripts/lib/session_http.py)
export SESSION_HTTP_IPV4
fixture="${COUCHCLIENT_SESSION_HOST_ROOT:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/../sts2-couch-coop}"
fixture=$(cd "$fixture" && pwd -P)
project="${SESSION_HOST_PROJECT:-$fixture/tests/CouchCoop.Mod.Tests}"
if [[ -z "${SESSION_HOST_DLL:-}" ]]; then
  (cd "$fixture" && mise exec -- dotnet build "$project" -p:CouchCoopBuildToLocalMods=false)
fi
mkdir -p artifacts/web
mise exec -- node --test scripts/lib/test-session-http.mjs
assembly="${SESSION_HOST_DLL:-$project/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll}"
mise exec -- node web/tests/session-join.mjs "$out" "$RS" "$fixture" "$assembly" "$@"

# The host's own view has no sound. Join a seat behind the same public relay.
unset COUCHCOOP_AUDIO COUCHCOOP_SESSION_A
COUCHCOOP_SESSION_HOST_BIND=127.0.0.1 COUCHCOOP_SESSION_WEBTRANSPORT=off \
  mise exec -- env XDG_DATA_HOME="$out/data" python3 -I tests/session_web_sound.py "$out" "$RS" "$assembly" "$PWD/build/web"
