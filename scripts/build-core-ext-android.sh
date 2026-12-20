#!/usr/bin/env bash
# Cross-build the Godot binding for Android arm64, API 24.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
if [[ "${COUCHCLIENT_CORE_EXT_BUILD:-}" != android ]]; then
  COUCHCLIENT_CORE_EXT_BUILD=android exec "$repo/scripts/heavy.sh" core-ext-android -- "$repo/scripts/build-core-ext-android.sh"
fi
ndk="${ANDROID_NDK_HOME:-$HOME/.local/android-sdk/ndk/27.2.12479018}"
bin="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
target=aarch64-linux-android
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$bin/aarch64-linux-android24-clang"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS='-C link-arg=-Wl,-z,max-page-size=16384'
[[ -x "$CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER" ]] || {
  echo "Missing Android NDK compiler: $CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER" >&2; exit 1;
}
cargo +stable build --offline --locked --lib --release --target "$target" --manifest-path "$repo/core/gdext/Cargo.toml"
out="$repo/shell/core_ext/build/android/arm64"
mkdir -p "$out"
library="$out/libcouch_core_ext.so"
"$bin/llvm-strip" --strip-all "$CARGO_TARGET_DIR/$target/release/libcouch_core_ext.so" -o "$library.tmp"
"$bin/llvm-readelf" -h -l -d --wide "$library.tmp" > "$out/elf.txt"
python3 - "$out/elf.txt" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()
assert re.search(r'Machine:\s+AArch64', text), 'expected arm64 ELF'
loads = re.findall(r'^\s*LOAD\s+.*\s(0x[0-9a-fA-F]+)\s*$', text, re.M)
assert loads and all(int(value, 16) >= 16384 for value in loads), loads
imports = re.findall(r'\(NEEDED\).*\[(.*)\]', text)
assert imports and set(imports) <= {'libc.so', 'libm.so', 'libdl.so', 'liblog.so'}, imports
print('Android arm64: LOAD alignment ' + ', '.join(loads) + '; imports: ' + ', '.join(imports))
PY
"$bin/llvm-nm" -D --defined-only "$library.tmp" | grep -E ' couch_core_ext_init$'
python3 -I "$repo/scripts/third-party-licenses.py" --target "$target" --toolchain-root "$ndk" \
  --out "$out/THIRD_PARTY_LICENSES.txt"
mv "$library.tmp" "$library"
sha256sum "$library"
stat -c '%s bytes' "$library"
