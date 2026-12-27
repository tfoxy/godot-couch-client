#!/usr/bin/env bash
# Build the browser's QR decoder, a module apart from the core's, into the ignored web package directory.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
out="$repo/web/core/pkg"
name=qr_decoder

if command -v mise >/dev/null 2>&1; then wasm_opt=(mise exec -- wasm-opt); else wasm_opt=(wasm-opt); fi
want="wasm-opt version 123"
have="$(cd "$repo" && "${wasm_opt[@]}" --version 2>&1)" || true
case "$have" in
  "$want" | "$want "*) ;;
  *) echo "The QR decoder needs $want (Binaryen; run 'mise install'), got: ${have:-nothing}" >&2; exit 1 ;;
esac

"$repo/scripts/heavy.sh" qr-wasm -- cargo build --offline --locked --release \
  --target wasm32-unknown-unknown --manifest-path "$repo/core/qr/wasm/Cargo.toml"
wasm-bindgen --target web --out-name "$name" --out-dir "$out" \
  "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/couch_qr_wasm.wasm"
wasm="$out/${name}_bg.wasm"
(cd "$repo" && "${wasm_opt[@]}" -O3 "$wasm" -o "$wasm")

raw_total=0
gzip_total=0
for file in "$wasm" "$out/$name.js"; do
  raw_bytes=$(wc -c < "$file")
  gzip_bytes=$(gzip -nc -9 < "$file" | wc -c)
  printf '%s: %s raw bytes, %s gzip bytes\n' "$(basename "$file")" "$raw_bytes" "$gzip_bytes"
  raw_total=$((raw_total + raw_bytes))
  gzip_total=$((gzip_total + gzip_bytes))
done
# Installed clients download the decoder with the rest of the site, so its size is bounded.
budget=$((600 * 1024))
printf 'QR decoder + glue: %s raw bytes, %s gzip bytes (budget %s gzip bytes)\n' "$raw_total" "$gzip_total" "$budget"
if (( gzip_total > budget )); then
  echo "QR decoder exceeds the gzip budget" >&2
  exit 1
fi
