#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo"
if [[ ! -d web/node_modules ]]; then
  mise exec -- pnpm --dir web install --frozen-lockfile
fi
if [[ ! -f web/core/pkg/couch_client_core_wasm.d.ts ]]; then
  "$repo/scripts/build-core-wasm.sh"
fi
mise exec -- pnpm --dir web typecheck
mise exec -- pnpm --dir web test
mise exec -- pnpm --dir web screenshots
