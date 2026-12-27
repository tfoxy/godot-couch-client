#!/usr/bin/env python3
"""Write the third-party licences of the host library for one target, as
scripts/third-party-licenses.py writes them for the core extension."""
import argparse
import importlib.util
from pathlib import Path
import subprocess
import sys

HOST = Path(__file__).resolve().parents[1]
TARGETS = {
    "x86_64-unknown-linux-gnu": "libcouch_host.so",
    "x86_64-pc-windows-gnullvm": "couch_host.dll",
    # A universal library has both architectures, with the same crates.
    "aarch64-apple-darwin": "libcouch_host.dylib",
}


def shared():
    """The core extension's generator, set to walk the host library's dependencies."""
    sys.dont_write_bytecode = True
    path = HOST.parent / "scripts/third-party-licenses.py"
    spec = importlib.util.spec_from_file_location("third_party_licenses", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.GDEXT = HOST / "godot"
    module.TARGETS = TARGETS
    crate_section = module.crate_section

    def with_qrcodegen(package):
        # The published crate has no licence file: its notice is the first comment of its source.
        if (package["name"], package["version"]) != ("qrcodegen", "1.8.0"):
            return crate_section(package)
        source = module.read_text(Path(package["manifest_path"]).parent / "src/lib.rs")
        notice = source[:source.index("*/") + 2]
        if "MIT License" not in notice:
            raise ValueError("qrcodegen's source no longer starts with its licence")
        return module.section(
            "Rust crate qrcodegen 1.8.0 (MIT)\nSource: https://crates.io/crates/qrcodegen/1.8.0",
            [("src/lib.rs", notice)])

    module.crate_section = with_qrcodegen
    return module


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=TARGETS, required=True)
    parser.add_argument("--toolchain-root", type=Path, help="llvm-mingw, for the Windows target")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if "windows" in args.target and args.toolchain_root is None:
        parser.error("--toolchain-root is required for Windows")
    try:
        text, crates = shared().build(args.target, args.toolchain_root)
        args.out.write_text(text, encoding="utf-8")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"licenses: {error}", file=sys.stderr)
        return 1
    print(f"licenses: {args.out}: {crates} linked crates ({len(text.encode())} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
