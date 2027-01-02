#!/usr/bin/env bash
# Build the shared core and browser glue into the ignored web package directory.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$repo"
if [[ -e "$repo/.git" ]]; then
  main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
fi
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
out="$repo/web/core/pkg"
name=couch_client_core_wasm

# The size budget holds only for optimized output, so the optimizer is required and pinned.
if command -v mise >/dev/null 2>&1; then wasm_opt=(mise exec -- wasm-opt); else wasm_opt=(wasm-opt); fi
want="wasm-opt version 123"
have="$(cd "$repo" && "${wasm_opt[@]}" --version 2>&1)" || true
case "$have" in
  "$want" | "$want "*) ;;
  *) echo "The web core needs $want (Binaryen; run 'mise install'), got: ${have:-nothing}" >&2; exit 1 ;;
esac
optimize() { (cd "$repo" && "${wasm_opt[@]}" -Oz "$1" -o "$1"); }

# Pairing hashes short records. Use the compact SHA-256 software backend in Wasm.
export CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS="${CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS:-} --cfg sha2_backend_soft=\"compact\""
"$repo/scripts/heavy.sh" core-wasm -- cargo build --offline --locked --release \
  --target wasm32-unknown-unknown --manifest-path "$repo/core/wasm/Cargo.toml"
wasm-bindgen --target web --out-name "$name" --out-dir "$out" \
  "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/$name.wasm"

wasm="$out/${name}_bg.wasm"
optimize "$wasm"

raw_total=0
gzip_total=0
for file in "$wasm" "$out/$name.js"; do
  raw_bytes=$(wc -c < "$file")
  gzip_bytes=$(gzip -nc -9 < "$file" | wc -c)
  printf '%s: %s raw bytes, %s gzip bytes\n' "$(basename "$file")" "$raw_bytes" "$gzip_bytes"
  raw_total=$((raw_total + raw_bytes))
  gzip_total=$((gzip_total + gzip_bytes))
done
# The browser proves itself at every approved join, so pairing belongs in the first load.
budget=$((166 * 1024))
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
optimize "$validator"
printf 'Optional predictor validator + glue: %s gzip bytes\n' \
  "$(gzip -nc -9 "$validator" "$out/guest_validator.js" | wc -c)"

# Only the dedicated site has an address page and scanner.
if [[ ${1:-} != --without-qr ]]; then "$repo/scripts/build-qr-wasm.sh"; fi
