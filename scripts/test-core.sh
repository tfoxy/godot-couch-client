#!/usr/bin/env bash
# Run the Rust core unit tests and shared contract vectors.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
exec "$repo/scripts/heavy.sh" core-test -- cargo test --locked --manifest-path "$repo/core/Cargo.toml" -- --nocapture
