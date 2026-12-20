#!/usr/bin/env bash
# Build the Godot binding of the shared client core for Linux x86_64.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
if [[ "${COUCHCLIENT_CORE_EXT_BUILD:-}" != linux ]]; then
  COUCHCLIENT_CORE_EXT_BUILD=linux exec "$repo/scripts/heavy.sh" core-ext-linux -- "$repo/scripts/build-core-ext.sh"
fi
cargo +stable build --offline --locked --lib --release --manifest-path "$repo/core/gdext/Cargo.toml"
out="$repo/shell/core_ext/build"
mkdir -p "$out"
python3 -I "$repo/scripts/third-party-licenses.py" --target x86_64-unknown-linux-gnu \
  --out "$out/THIRD_PARTY_LICENSES.txt"
install -m 755 "$CARGO_TARGET_DIR/release/libcouch_core_ext.so" "$out/libcouch_core_ext.so"
sha256sum "$out/libcouch_core_ext.so"
stat -c '%s bytes' "$out/libcouch_core_ext.so"
