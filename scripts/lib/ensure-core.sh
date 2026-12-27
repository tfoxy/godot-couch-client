#!/usr/bin/env bash
# Check each consumed output independently, including glue and declarations.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
shopt -s globstar
# Both bindings compile the QR decoder.
inputs=("$repo/core/qr/"{Cargo.toml,Cargo.lock,src/**})
case "$1" in
  ext)
    binding=gdext
    outputs=("$repo/shell/core_ext/build/libcouch_core_ext.so")
    ;;
  wasm)
    binding=wasm
    pkg="$repo/web/core/pkg/couch_client_core_wasm"
    validator="$repo/web/core/pkg/guest_validator"
    qr="$repo/web/core/pkg/qr_decoder"
    outputs=("$pkg.js" "${pkg}_bg.wasm" "$pkg.d.ts" "$validator.js" "${validator}_bg.wasm" "$validator.d.ts"
      "$qr.js" "${qr}_bg.wasm" "$qr.d.ts")
    inputs+=("$repo/scripts/build-qr-wasm.sh" "$repo/core/qr/wasm/"{Cargo.toml,Cargo.lock,src/**})
    ;;
  *) exit 2 ;;
esac
build="$repo/scripts/build-core-$1.sh"
inputs+=("$build" "$repo/core/"{,"$binding/"}{Cargo.toml,Cargo.lock,src/**})
for output in "${outputs[@]}"; do
  if [[ ! -f "$output" ]]; then
    exec "$build"
  fi
  for input in "${inputs[@]}"; do
    if [[ "$input" -nt "$output" ]]; then
      exec "$build"
    fi
  done
done
