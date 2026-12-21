#!/usr/bin/env bash
# Build the shared core and browser glue into the ignored web package directory.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
out="$repo/web/core/pkg"
name=couch_client_core_wasm

"$repo/scripts/heavy.sh" core-wasm -- cargo build --offline --locked --release \
  --target wasm32-unknown-unknown --manifest-path "$repo/core/wasm/Cargo.toml"
wasm-bindgen --target web --out-name "$name" --out-dir "$out" \
  "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/$name.wasm"

wasm="$out/${name}_bg.wasm"
if command -v wasm-opt >/dev/null 2>&1; then
  wasm-opt -Oz "$wasm" -o "$wasm"
fi

raw_total=0
gzip_total=0
for file in "$wasm" "$out/$name.js"; do
  raw_bytes=$(wc -c < "$file")
  gzip_bytes=$(gzip -nc -9 < "$file" | wc -c)
  printf '%s: %s raw bytes, %s gzip bytes\n' "$(basename "$file")" "$raw_bytes" "$gzip_bytes"
  raw_total=$((raw_total + raw_bytes))
  gzip_total=$((gzip_total + gzip_bytes))
done
budget=$((150 * 1024))
printf 'Core + glue: %s raw bytes, %s gzip bytes (budget %s gzip bytes)\n' "$raw_total" "$gzip_total" "$budget"
if (( gzip_total > budget )); then
  echo "Core wasm exceeds the gzip budget" >&2
  exit 1
fi

# A separate installed module keeps module parsing off the baseline load path.
export CARGO_TARGET_DIR="$CARGO_TARGET_DIR/guest-validator"
"$repo/scripts/heavy.sh" guest-validator -- cargo build --offline --locked --release \
  --features validator --target wasm32-unknown-unknown --manifest-path "$repo/core/wasm/Cargo.toml"
wasm-bindgen --target web --out-name guest_validator --out-dir "$out" \
  "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/$name.wasm"
validator="$out/guest_validator_bg.wasm"
if command -v wasm-opt >/dev/null 2>&1; then
  wasm-opt -Oz "$validator" -o "$validator"
fi
printf 'Optional predictor validator + glue: %s gzip bytes\n' \
  "$(gzip -nc -9 "$validator" "$out/guest_validator.js" | wc -c)"
