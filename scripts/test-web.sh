#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo"
if [[ ! -d web/node_modules ]]; then
  mise exec -- pnpm --dir web install --frozen-lockfile
fi
bash "$repo/scripts/lib/ensure-core.sh" wasm
mise exec -- pnpm --dir web typecheck
mise exec -- pnpm --dir web test
mise exec -- pnpm --dir web screenshots
