#!/usr/bin/env bash
# Production web build against a standalone session fixture, with the pack root absent.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
cd "$REPO"
if [[ ! -v SESSION_WEB_ADMITTED ]]; then
  exec scripts/heavy.sh session-web -- env SESSION_WEB_ADMITTED=1 bash "$0"
fi
# Exercise the default client against a host that offers only live view.
export COUCHCOOP_SESSION_B=0
fixture="${COUCHCLIENT_SESSION_HOST_ROOT:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/../sts2-couch-coop}"
fixture=$(cd "$fixture" && pwd -P)
project=tests/CouchCoop.Mod.Tests
(cd "$fixture" && mise exec -- dotnet build "$project" -p:CouchCoopBuildToLocalMods=false)
[[ -d web/node_modules ]] || mise exec -- pnpm --dir web install --frozen-lockfile
bash scripts/lib/ensure-core.sh wasm
mise exec -- pnpm --dir web build
scripts/prepare-web.sh --from-dist
mkdir -p .local artifacts/web
out=$(mktemp -d "$REPO/.local/web-session.XXXXXX")
trap 'rm -rf "$out"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
  -keyout "$out/key.pem" -out "$out/cert.pem" 2>/dev/null
mise exec -- node web/tests/session-join.mjs "$out" "$RS" "$fixture" "$project/bin/Debug/net9.0/CouchCoop.Mod.Tests.dll"
