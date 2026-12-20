#!/usr/bin/env bash
# Run the native and wasm core tests and shared contract vectors.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
"$repo/scripts/heavy.sh" core-test -- cargo test --locked --manifest-path "$repo/core/Cargo.toml" -- --nocapture
pkg="$repo/web/core/pkg/couch_client_core_wasm"
if [[ ! -f "$pkg.js" || ! -f "${pkg}_bg.wasm" || ! -f "$pkg.d.ts" ]]; then
  "$repo/scripts/build-core-wasm.sh"
fi
exec mise exec -- node "$repo/tests/run_core_wasm.mjs"
