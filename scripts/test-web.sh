#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo"
if [[ ! -d web/node_modules ]]; then
  mise exec -- pnpm --dir web install --frozen-lockfile
fi
bash "$repo/scripts/lib/ensure-core.sh" wasm
mise exec -- pnpm --dir web build
# The browsers keep their profiles and shared memory in TMPDIR: gigabytes a run that nothing reads afterwards.
if [[ -w /dev/shm ]]; then
  TMPDIR="$(mktemp -d /dev/shm/couch-web.XXXXXX)"
  export TMPDIR
  trap 'rm -rf "$TMPDIR"' EXIT
fi
mise exec -- pnpm --dir web test
mise exec -- pnpm --dir web screenshots
# Each language at three window sizes, in headless Chromium.
mise exec -- node web/tests/language-layout.ts
