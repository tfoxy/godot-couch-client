#!/usr/bin/env bash
# Build the host library for one platform: the stripped library, couch_host.gdextension and
# THIRD_PARTY_LICENSES.txt, in DIR.
#   usage: host/scripts/build.sh --target linux|windows|macos --out DIR
# linux (on Linux x86_64) makes libcouch_host.so, windows (x64, cross-built with the pinned
# llvm-mingw of Scenewire) couch_host.dll, macos (only on a Mac) a universal libcouch_host.dylib.
set -euo pipefail
host="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
repo="$(dirname "$host")"

usage() {
  echo 'usage: host/scripts/build.sh --target linux|windows|macos --out DIR' >&2
  exit 2
}
target='' out=''
while [[ $# -gt 0 ]]; do
  case $1 in
    --target) target="${2:-}" ;;
    --out) out="${2:-}" ;;
    *) usage ;;
  esac
  shift 2 || usage
done
[[ -n $out ]] || usage
case $target in
  linux)
    [[ "$(uname -sm)" == 'Linux x86_64' ]] || { echo 'build.sh: --target linux needs Linux x86_64' >&2; exit 2; }
    ;;
  windows) ;;
  macos)
    [[ "$(uname -s)" == Darwin ]] || {
      echo "build.sh: --target macos needs a Mac: the library links against Apple's SDK and lipo joins its two architectures" >&2
      exit 2
    }
    ;;
  *) usage ;;
esac
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"

if [[ "${COUCH_HOST_BUILD:-}" != "$target" ]]; then
  COUCH_HOST_BUILD="$target" exec "$repo/scripts/heavy.sh" "host-$target" -- \
    bash "$host/scripts/build.sh" --target "$target" --out "$out"
fi

# A build folder per checkout: cargo takes the same crate of two checkouts for one, and reuses the
# newer build of either.
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$repo/.local/cache/cargo-host}"
build=(cargo build --offline --locked --release --manifest-path "$host/Cargo.toml" -p couch-host)

case $target in
  linux)
    licenses=(--target x86_64-unknown-linux-gnu)
    "${build[@]}" --target x86_64-unknown-linux-gnu
    library=libcouch_host.so
    strip --strip-all -o "$out/$library.tmp" "$CARGO_TARGET_DIR/x86_64-unknown-linux-gnu/release/$library"
    ;;
  windows)
    source "$repo/scripts/lib/paths.sh"
    source "$RS/scripts/lib/llvm-mingw.sh"
    tool="${GRC_LLVM_MINGW_CACHE:-$HOME/.cache/godot-render-stream/llvm-mingw}/$LLVM_MINGW_TAG/${LLVM_MINGW_ASSET%.tar.xz}"
    [[ -f "$tool/.grc-verified" && "$(cat "$tool/.grc-verified")" = "$LLVM_MINGW_SHA256" ]] || {
      echo 'Missing verified llvm-mingw toolchain; install it before this build' >&2
      exit 1
    }
    triple=x86_64-pc-windows-gnullvm
    export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER="$tool/bin/x86_64-w64-mingw32-clang"
    # The static CRT feature and link flag together keep libunwind.dll out of the import table.
    export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_RUSTFLAGS='-C target-feature=+crt-static -C link-arg=-static'
    licenses=(--target "$triple" --toolchain-root "$tool")
    "${build[@]}" --target "$triple"
    library=couch_host.dll
    "$tool/bin/llvm-strip" --strip-all "$CARGO_TARGET_DIR/$triple/release/$library" -o "$out/$library.tmp"
    "$tool/bin/llvm-readobj" --file-headers --coff-exports --coff-imports "$out/$library.tmp" |
      python3 -I -c '
import re
import sys

text = sys.stdin.read()
assert "Machine: IMAGE_FILE_MACHINE_AMD64" in text, "expected a Windows x64 library"
exports = set(re.findall(r"Export \{.*?\n  Name: (\S+)", text, re.S))
wanted = {"couch_host_" + name for name in (
    "abi_version", "acquire", "call", "free", "gdextension_init", "poll", "reason", "release",
    "start", "stop", "wait")}
assert exports == wanted, sorted(exports ^ wanted)
imports = re.findall(r"Import \{\n  Name: (\S+)", text)
assert imports, "no imports inspected"
system = {"advapi32.dll", "bcrypt.dll", "bcryptprimitives.dll", "iphlpapi.dll", "kernel32.dll",
          "ntdll.dll", "ole32.dll", "shell32.dll", "ucrtbase.dll", "userenv.dll", "ws2_32.dll"}
for name in imports:
    assert name.lower() in system or re.fullmatch(r"api-ms-win-[\w-]+\.dll", name.lower()), name
print("Windows x64: imports: " + ", ".join(imports))
'
    ;;
  macos)
    licenses=(--target aarch64-apple-darwin)
    for arch in aarch64 x86_64; do "${build[@]}" --target "$arch-apple-darwin"; done
    library=libcouch_host.dylib
    lipo -create -output "$out/$library.tmp" \
      "$CARGO_TARGET_DIR"/{aarch64,x86_64}-apple-darwin/release/"$library"
    strip -x "$out/$library.tmp"
    ;;
esac

python3 -I "$host/scripts/licenses.py" "${licenses[@]}" --out "$out/THIRD_PARTY_LICENSES.txt"
mv "$out/$library.tmp" "$out/$library"
cp "$host/godot/couch_host.gdextension" "$out/couch_host.gdextension"
printf '%s: %s bytes\n' "$out/$library" "$(wc -c <"$out/$library" | tr -d ' ')"
