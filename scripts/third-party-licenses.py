#!/usr/bin/env python3
"""Write redistributable notices for the native CouchCore library for one target."""
import argparse
import html
import json
from pathlib import Path
import re
import subprocess
import sys


REPO = Path(__file__).resolve().parents[1]
GDEXT = REPO / "core/gdext"
TARGETS = {
    "x86_64-unknown-linux-gnu": "libcouch_core_ext.so",
    "aarch64-linux-android": "libcouch_core_ext.so",
    "x86_64-pc-windows-gnullvm": "couch_core_ext.dll",
}
LICENSE_FILE = re.compile(r"^(licen[cs]e|copying|notice)", re.IGNORECASE)


def read_text(path):
    text = path.read_text(encoding="utf-8", errors="replace").strip()
    if not text:
        raise ValueError(f"Empty licence file: {path}")
    return text


def section(title, texts):
    return "\n".join(["=" * 80, title, "=" * 80, ""] + [
        f"--- {name} ---\n\n{text}\n" for name, text in texts
    ])


def linked_crates(target):
    metadata = json.loads(subprocess.check_output([
        "cargo", "+stable", "metadata", "--offline", "--locked", "--format-version", "1",
        "--filter-platform", target, "--manifest-path", str(GDEXT / "Cargo.toml"),
    ], text=True))
    packages = {pkg["id"]: pkg for pkg in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    stack = [metadata["resolve"]["root"]]
    reached, linked, macros = set(), [], []
    while stack:
        identity = stack.pop()
        if identity in reached:
            continue
        reached.add(identity)
        pkg = packages[identity]
        if any("proc-macro" in item["kind"] for item in pkg["targets"]):
            macros.append(pkg)
            continue
        if pkg["source"] is not None:
            linked.append(pkg)
        stack.extend(dep["pkg"] for dep in nodes[identity]["deps"]
                     if any(kind["kind"] is None for kind in dep["dep_kinds"]))
    key = lambda pkg: (pkg["name"], pkg["version"])
    return sorted(linked, key=key), sorted(macros, key=key)


def crate_section(pkg):
    name, version, declared = pkg["name"], pkg["version"], pkg["license"]
    directory = Path(pkg["manifest_path"]).parent
    files = []
    for path in sorted(directory.iterdir()):
        if LICENSE_FILE.match(path.name):
            if path.is_file():
                files.append(path)
            elif path.is_dir():
                files.extend(item for item in sorted(path.iterdir()) if item.is_file())
    texts = [(str(path.relative_to(directory)), read_text(path)) for path in files]
    # The published gdext 0.5.6 crates declare MPL-2.0 and carry copyright
    # headers in their source files, but omit the full licence text.
    if not texts and name in {"godot", "godot-core", "godot-cell", "godot-ffi"} \
            and version == "0.5.6" and declared == "MPL-2.0":
        texts = [("MPL-2.0", "Copyright (c) godot-rust; Bromeon and contributors.\n\n"
                  + read_text(GDEXT / "licenses/MPL-2.0.txt"))]
    # wasmparser omits the standalone licence files from the registry archive.
    # Its crate root carries the Mozilla copyright and Apache 2.0 notice.
    if not texts and name == "wasmparser" and version in {"0.228.0", "0.245.1"} and "Apache-2.0" in declared.split(" OR "):
        texts = [("Apache-2.0", "Copyright 2017 Mozilla Foundation\n\n" + read_text(REPO / "LICENSE"))]
    # The Wasmi workspace distributes its licence at the repository root.
    # The archived text is from the commit recorded in these crates' .cargo_vcs_info.json.
    if (not texts and name in {"wasmi", "wasmi_core", "wasmi_ir", "wasmi_collections"}
            and version == "2.0.6" and declared == "MIT/Apache-2.0"):
        texts = [("MIT", read_text(GDEXT / "licenses/wasmi-MIT.txt"))]
    if not texts or not declared:
        raise ValueError(f"Crate {name} {version} has no licence text ({declared})")
    source = f"https://crates.io/crates/{name}/{version}"
    return section(f"Rust crate {name} {version} ({declared})\nSource: {source}", texts)


def rust_std_section():
    sysroot = Path(subprocess.check_output(["rustc", "+stable", "--print", "sysroot"], text=True).strip())
    docs = sysroot / "share/doc/rust"
    markup = read_text(docs / "COPYRIGHT-library.html")
    markup = re.sub(r"<(script|style)\b[^>]*>.*?</\1>", "", markup, flags=re.S | re.I)
    markup = re.sub(r"<br\s*/?>|</(p|div|li|h[1-6]|tr|pre)>", "\n", markup, flags=re.I)
    copyright_text = html.unescape(re.sub(r"<[^>]+>", "", markup))
    copyright_text = re.sub(r"\n{3,}", "\n\n", copyright_text).strip()
    return section("Rust standard library", [
        ("COPYRIGHT-library", copyright_text),
        ("MIT.txt", read_text(docs / "licenses/MIT.txt")),
        ("Apache-2.0.txt", read_text(docs / "licenses/Apache-2.0.txt")),
    ])


def build(target, toolchain):
    library = TARGETS[target]
    parts = [f"Third-party licences for {library} ({target})",
             "\nCouch Client's own code is covered by its LICENSE and NOTICE.\n"
             "The following components are linked into the extension.\n", rust_std_section()]
    if target == "aarch64-linux-android":
        parts.append(section("Android NDK LLVM runtimes", [
            ("NOTICE", read_text(toolchain / "toolchains/llvm/prebuilt/linux-x86_64/NOTICE")),
        ]))
    elif target == "x86_64-pc-windows-gnullvm":
        parts.append(section("llvm-mingw LLVM and mingw-w64 runtimes", [
            ("LICENSE.TXT", read_text(toolchain / "LICENSE.TXT")),
            ("COPYING.MinGW-w64-runtime.txt", read_text(
                toolchain / "x86_64-w64-mingw32/share/mingw32/COPYING.MinGW-w64-runtime.txt")),
        ]))
    linked, macros = linked_crates(target)
    parts.extend(crate_section(pkg) for pkg in linked)
    if macros:
        parts.append("Procedural macros (compile-time): " + ", ".join(
            f"{pkg['name']} {pkg['version']}" for pkg in macros))
    return "\n\n".join(parts) + "\n", len(linked)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=TARGETS, required=True)
    parser.add_argument("--toolchain-root", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.target != "x86_64-unknown-linux-gnu" and args.toolchain_root is None:
        parser.error("--toolchain-root is required for cross targets")
    try:
        text, crates = build(args.target, args.toolchain_root)
        args.out.write_text(text, encoding="utf-8")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"third-party-licenses: {error}", file=sys.stderr)
        return 1
    print(f"third-party-licenses: {args.out}: {crates} linked crates ({len(text.encode())} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
