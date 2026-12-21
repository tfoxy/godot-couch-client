#!/usr/bin/env bash
# Check each consumed output independently, including glue and declarations.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
case "$1" in
  ext)
    binding=gdext
    outputs=("$repo/shell/core_ext/build/libcouch_core_ext.so")
    ;;
  wasm)
    binding=wasm
    pkg="$repo/web/core/pkg/couch_client_core_wasm"
    validator="$repo/web/core/pkg/guest_validator"
    outputs=("$pkg.js" "${pkg}_bg.wasm" "$pkg.d.ts" "$validator.js" "${validator}_bg.wasm" "$validator.d.ts")
    ;;
  *) exit 2 ;;
esac
build="$repo/scripts/build-core-$1.sh"
shopt -s globstar
for output in "${outputs[@]}"; do
  if [[ ! -f "$output" ]]; then
    exec "$build"
  fi
  for input in "$build" "$repo/core/"{,"$binding/"}{Cargo.toml,Cargo.lock,src/**}; do
    if [[ "$input" -nt "$output" ]]; then
      exec "$build"
    fi
  done
done
