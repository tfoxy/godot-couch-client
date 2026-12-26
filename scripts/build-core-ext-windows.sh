#!/usr/bin/env bash
# Cross-build the Godot binding for Windows x64 with the pinned llvm-mingw toolchain.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
main="$(dirname "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)")"
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$main/.local/cache/cargo-core}"
if [[ "${COUCHCLIENT_CORE_EXT_BUILD:-}" != windows ]]; then
  COUCHCLIENT_CORE_EXT_BUILD=windows exec "$REPO/scripts/heavy.sh" core-ext-windows -- "$REPO/scripts/build-core-ext-windows.sh"
fi
source "$RS/scripts/lib/llvm-mingw.sh"
tool="${GRC_LLVM_MINGW_CACHE:-$HOME/.cache/godot-render-stream/llvm-mingw}/$LLVM_MINGW_TAG/${LLVM_MINGW_ASSET%.tar.xz}"
[[ -f "$tool/.grc-verified" && "$(cat "$tool/.grc-verified")" = "$LLVM_MINGW_SHA256" ]] || {
  echo 'Missing verified llvm-mingw toolchain; install it before this build' >&2; exit 1;
}
bin="$tool/bin"
target=x86_64-pc-windows-gnullvm
export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER="$bin/x86_64-w64-mingw32-clang"
# The static CRT feature and link flag together keep libunwind.dll out of the import table.
export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_RUSTFLAGS='-C target-feature=+crt-static -C link-arg=-static'
cargo +stable build --offline --locked --lib --release --target "$target" --manifest-path "$REPO/core/gdext/Cargo.toml"
out="$REPO/shell/core_ext/build/windows/x86_64"
mkdir -p "$out"
library="$out/couch_core_ext.dll"
"$bin/llvm-strip" --strip-all "$CARGO_TARGET_DIR/$target/release/couch_core_ext.dll" -o "$library.tmp"
"$bin/llvm-readobj" --file-headers --coff-exports --coff-imports "$library.tmp" > "$out/pe.txt"
python3 - "$out/pe.txt" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()
assert 'Machine: IMAGE_FILE_MACHINE_AMD64' in text, 'expected Windows x64 PE'
exports = re.findall(r'Export \{.*?\n  Name: (\S+)', text, re.S)
assert exports == ['couch_core_ext_init'], exports
imports = re.findall(r'Import \{\n  Name: (\S+)', text)
assert imports, 'no PE imports inspected'
for name in imports:
    assert name.lower() in {'kernel32.dll', 'advapi32.dll', 'bcrypt.dll', 'bcryptprimitives.dll',
                            'ntdll.dll', 'userenv.dll', 'ws2_32.dll', 'ucrtbase.dll', 'iphlpapi.dll',
                            'api-ms-win-core-synch-l1-2-0.dll'} or re.fullmatch(
                                r'api-ms-win-crt-[\w-]+\.dll', name.lower()), name
print('Windows x64: exports: ' + ', '.join(exports) + '; imports: ' + ', '.join(imports))
PY
python3 -I "$REPO/scripts/third-party-licenses.py" --target "$target" --toolchain-root "$tool" \
  --out "$out/THIRD_PARTY_LICENSES.txt"
mv "$library.tmp" "$library"
sha256sum "$library"
stat -c '%s bytes' "$library"
