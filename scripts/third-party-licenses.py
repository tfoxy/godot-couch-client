#!/usr/bin/env python3
"""Write redistributable notices for the native CouchCore library of one target, or for the web site."""
import argparse
import html
import json
import os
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
WEB_TARGET = "wasm32-unknown-unknown"
# Vue's `vue` entry reaches the browser through this package. The rest of its
# dependencies are the template compiler and server renderer, which are not bundled.
VUE_RUNTIME = "@vue/runtime-dom"
# Type declarations only, so no code of theirs reaches the bundle.
TYPE_ONLY = {"csstype"}
VITE_BUNDLED = "# Licenses of bundled dependencies"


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
    # The published crate has no licence file. The archived text is from the
    # commit recorded in its .cargo_vcs_info.json.
    if not texts and name == "profiling" and version == "1.0.18" and declared == "MIT OR Apache-2.0":
        texts = [("MIT", read_text(GDEXT / "licenses/profiling-MIT.txt"))]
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


def scenewire_root():
    """The checkout the web build compiles, resolved as every other entry point resolves it."""
    return Path(subprocess.check_output(
        ["bash", "-c", 'source "$1" && printf %s "$SCENEWIRE"', "bash", str(REPO / "scripts/lib/paths.sh")],
        text=True))


def wasm_packages(manifest, features):
    """The packages linked into one Wasm module.

    `cargo metadata` unifies features across platforms and so names crates the module never
    links. `cargo tree` decides the set; the metadata supplies each package's files.
    """
    options = ["--offline", "--locked", "--manifest-path", str(manifest)]
    if features:
        options += ["--features", ",".join(features)]
    tree = subprocess.check_output([
        "cargo", "+stable", "tree", *options, "--target", WEB_TARGET,
        "--edges", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}",
    ], text=True)
    wanted = {(words[0], words[1].removeprefix("v")) for line in tree.splitlines() if (words := line.split())}
    metadata = json.loads(subprocess.check_output([
        "cargo", "+stable", "metadata", *options, "--format-version", "1", "--filter-platform", WEB_TARGET,
    ], text=True))
    packages = [pkg for pkg in metadata["packages"] if (pkg["name"], pkg["version"]) in wanted]
    if len(packages) != len(wanted):
        raise ValueError(f"cargo tree and cargo metadata disagree for {manifest}")
    return packages


def web_crates(scenewire, hosted=False):
    """Every registry crate linked into the site's Wasm modules, each version once."""
    core = REPO / "core/wasm/Cargo.toml"
    qr = REPO / "core/qr/wasm/Cargo.toml"
    receiver = scenewire / "render-stream/web/gsw-rs/Cargo.toml"
    crates = {}
    modules = [(core, ()), (core, ("validator",)), (receiver, ())]
    if not hosted:
        modules.append((qr, ()))
    for manifest, features in modules:
        for pkg in wasm_packages(manifest, features):
            if pkg["source"] is not None:
                crates[pkg["name"], pkg["version"]] = pkg
                continue
            # Path crates are covered by their checkout's own licence, unless vendored.
            path = Path(pkg["manifest_path"]).resolve()
            if "vendor" in path.parts or not (path.is_relative_to(REPO) or path.is_relative_to(scenewire)):
                raise ValueError(f"No licence rule for path crate {pkg['name']} {pkg['version']}")
    return [crates[key] for key in sorted(crates)]


def transcoder_sections(scenewire):
    """The Basis transcoder Wasm and everything its Emscripten build links into it."""
    rs = scenewire / "render-stream"
    script = read_text(rs / "scripts/build-basis-transcoder.sh")
    pinned = re.search(r'^EXPECTED_EMCC="([^"]+)"$', script, re.M)
    if not pinned:
        raise ValueError("Cannot find the transcoder's Emscripten version")
    emsdk = Path(os.environ.get("EMSDK_DIR") or Path.home() / ".cache/godot-render-stream/emsdk")
    emscripten = emsdk / "upstream/emscripten"
    version = read_text(emscripten / "emscripten-version.txt").strip('"')
    if version != pinned[1]:
        raise ValueError(f"The transcoder is built with Emscripten {pinned[1]}, not {version}")
    header = read_text(rs / "third_party/basis_universal/transcoder/basisu_transcoder.h")
    copyright_lines = [line for line in header.splitlines() if line.startswith("// Copyright")]
    if not copyright_lines:
        raise ValueError("Cannot find the Basis Universal copyright line")
    libraries = emscripten / "system/lib"
    # The default allocator carries its terms in its source, not in a licence file.
    allocator = re.search(r"This is a version \(aka dlmalloc\).*?(?=\n[ \t]*\n)",
                          read_text(libraries / "dlmalloc.c"), re.S)
    if not allocator or "released to the public domain" not in allocator[0]:
        raise ValueError("Cannot find the public domain declaration of Emscripten's dlmalloc.c")
    declaration = "\n".join(line.strip() for line in allocator[0].splitlines())
    return [
        section("Basis Universal transcoder (basis_transcoder.wasm)", [
            ("Copyright", "\n".join(line.removeprefix("// ") for line in copyright_lines)),
            ("LICENSE", read_text(rs / "third_party/basis_universal/LICENSE")),
        ]),
        section("Zstandard decompressor (basis_transcoder.wasm)", [
            ("LICENSE", read_text(rs / "capture/vendor/zstd/LICENSE")),
        ]),
        section(f"Emscripten {version} C and C++ runtime (basis_transcoder.wasm)", [
            ("C allocator declaration (system/lib/dlmalloc.c)", declaration),
        ] + [
            (name, read_text(path)) for name, path in (
                ("Emscripten LICENSE", emscripten / "LICENSE"),
                ("musl COPYRIGHT", libraries / "libc/musl/COPYRIGHT"),
                ("libc++ LICENSE.TXT", libraries / "libcxx/LICENSE.TXT"),
                ("libc++abi LICENSE.TXT", libraries / "libcxxabi/LICENSE.TXT"),
                ("compiler-rt LICENSE.TXT", libraries / "compiler-rt/LICENSE.TXT"),
                ("LLVM libc LICENSE.TXT", libraries / "llvm-libc/LICENSE.TXT"),
            )
        ]),
    ]


def installed_package(importer, name):
    """A dependency's directory in pnpm's layout: beside the package that imports it."""
    # A scoped package sits one directory further below its node_modules.
    modules = importer.parents[1 if importer.parent.name.startswith("@") else 0]
    directory = (modules / name).resolve()
    if not (directory / "package.json").is_file():
        raise ValueError(f"npm package {name} is not installed; run pnpm install in web/")
    return directory


def npm_section(directory, licence_text=None):
    package = json.loads(read_text(directory / "package.json"))
    name, version, declared = package["name"], package["version"], package.get("license")
    texts = [(path.name, read_text(path)) for path in sorted(directory.iterdir())
             if path.is_file() and LICENSE_FILE.match(path.name)]
    if licence_text:
        texts = [(label, licence_text(text)) for label, text in texts]
    if not texts or not declared:
        raise ValueError(f"npm package {name} {version} has no licence text ({declared})")
    source = f"https://www.npmjs.com/package/{name}/v/{version}"
    return section(f"npm package {name} {version} ({declared})\nSource: {source}", texts)


def vite_own_licence(text):
    # The rest covers Vite's build tools, none of which reach the site.
    own, marker, _ = text.partition(VITE_BUNDLED)
    if not marker:
        raise ValueError("Vite's licence file no longer separates its bundled dependencies")
    if not own.strip():
        raise ValueError("Vite's licence file has no licence of its own before its bundled dependencies")
    return own.strip()


def npm_sections(web):
    manifest = json.loads(read_text(web / "package.json"))
    unknown = sorted(set(manifest.get("dependencies", {})) - {"vue"})
    if unknown:
        raise ValueError(f"No licence rule for runtime dependencies: {', '.join(unknown)}")
    modules = web / "node_modules"
    directories = {}
    for name in ("vue", "vite", "@vitejs/plugin-vue"):
        if not (modules / name / "package.json").is_file():
            raise ValueError(f"npm package {name} is not installed; run pnpm install in web/")
        directories[name] = (modules / name).resolve()
    pending = [(directories["vue"], VUE_RUNTIME)]
    runtime = {}
    while pending:
        importer, name = pending.pop()
        if name in runtime or name in TYPE_ONLY:
            continue
        runtime[name] = installed_package(importer, name)
        package = json.loads(read_text(runtime[name] / "package.json"))
        pending.extend((runtime[name], dependency) for dependency in package.get("dependencies", {}))
    # Vite adds its module-preload helpers to the entry script, and its Vue
    # plugin adds the component export helper.
    return ([npm_section(directories["vue"])]
            + [npm_section(runtime[name]) for name in sorted(runtime)]
            + [npm_section(directories["vite"], vite_own_licence),
               npm_section(directories["@vitejs/plugin-vue"])])


def build_web(hosted=False):
    scenewire = scenewire_root()
    client = scenewire / "packages/render-stream-client"
    parts = [
        "Licences for the Couch Client web site",
        "\nThe site distributes the components below: Couch Client, the Scenewire receiver\n"
        "and the third-party code compiled or bundled into them.\n",
        section("Couch Client", [(name, read_text(REPO / name)) for name in ("LICENSE", "NOTICE")]),
        section("Scenewire", [(name, read_text(scenewire / name)) for name in ("LICENSE", "NOTICE")]
                + [("THIRD-PARTY-NOTICES", read_text(client / "THIRD-PARTY-NOTICES"))]),
    ]
    third_party = [rust_std_section()]
    crates = web_crates(scenewire, hosted)
    third_party += [crate_section(pkg) for pkg in crates]
    third_party += transcoder_sections(scenewire)
    third_party += npm_sections(REPO / "web")
    # Couch Client and Scenewire are components too.
    return "\n\n".join(parts + third_party) + "\n", len(third_party) + 2, len(crates)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--target", choices=TARGETS)
    mode.add_argument("--web", action="store_true", help="notices for everything the web site distributes")
    mode.add_argument("--hosted", action="store_true", help="web notices without the scanner")
    parser.add_argument("--toolchain-root", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.target not in (None, "x86_64-unknown-linux-gnu") and args.toolchain_root is None:
        parser.error("--toolchain-root is required for cross targets")
    try:
        if args.web or args.hosted:
            text, components, crates = build_web(args.hosted)
            summary = f"{components} components, {crates} of them Rust crates"
        else:
            text, crates = build(args.target, args.toolchain_root)
            summary = f"{crates} linked crates"
        args.out.write_text(text, encoding="utf-8")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"third-party-licenses: {error}", file=sys.stderr)
        return 1
    print(f"third-party-licenses: {args.out}: {summary} ({len(text.encode())} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
