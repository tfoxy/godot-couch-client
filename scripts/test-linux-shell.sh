#!/usr/bin/env bash
# Exercise the actual AppImage without FUSE or network access on four desktop baselines.
set -euo pipefail
unset DISPLAY WAYLAND_DISPLAY
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [[ ${LINUX_TEST_ADMITTED:-} != 1 ]]; then
  LINUX_TEST_ADMITTED=1 exec "$repo/scripts/heavy.sh" linux-containers --cpu 2 -- "$repo/scripts/test-linux-shell.sh"
fi
out="$repo/build/linux"
image="$out/godot-couch-x86_64.AppImage"
export XDG_DATA_HOME="$repo/.local/linux-test-data"
mkdir -p "$XDG_DATA_HOME"
python3 - "$image" "$out/build.json" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

image, report = map(Path, sys.argv[1:])
metadata = json.loads(report.read_text())
with image.open("rb") as stream:
    assert hashlib.file_digest(stream, "sha256").hexdigest() == metadata["appimage_sha256"]

images = {
    "ubuntu:22.04": "f8094bc50f643efc04935a4bc01e4050c7e117cfaefc6653c8215aa876f7762f",
    "debian:12": "b67460dbc208490b4a9bc304fbf64bdbba683ac535343686e2fe5639eeffd9e6",
    "fedora:43": "f01112b9a1f1d0504ad962d9adfa401425033f8ab067e0a821904ebdde5b8ca5",
    "archlinux:latest": "2ae190ae22928877ca9c8c3b6f4843db3462597fea2c376958402e05715f731c",
}


def check(label, command, extensions):
    ok = len(extensions) == 2
    result = subprocess.run([*command, "--headless", "--", "--self-check"],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
    lines = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    expected = {"extensions": extensions, "main_scene": True, "line_breaks": True, "ok": ok,
                "version": metadata["app_version"]}
    if result.returncode != (0 if ok else 1) or lines != [expected]:
        print(f"FAIL {label} exit={result.returncode}\n{result.stdout}", flush=True)
        return False
    print(f"PASS {label} exit={result.returncode} {lines[0]}", flush=True)
    return True


def container(tag):
    ref = tag.split(":")[0] + "@sha256:" + images[tag]
    if subprocess.run(["docker", "image", "inspect", ref], capture_output=True).returncode:
        subprocess.run(["docker", "pull", ref], check=True)
    return check(tag, ["docker", "run", "--rm", "--network", "none", "--cpus", "1",
                       "-e", f"XDG_DATA_HOME={image.parent}/container-data", "-v", f"{image}:/app:ro",
                       ref, "/app", "--appimage-extract-and-run"], ["CouchCore", "RsCore"])


with ThreadPoolExecutor(max_workers=2) as pool:
    results = list(pool.map(container, images))
os.environ.pop("APPDIR", None)
with tempfile.TemporaryDirectory(dir=image.parent) as temp:
    subprocess.run([image, "--appimage-extract"], cwd=temp, check=True, stdout=subprocess.DEVNULL)
    app = Path(temp) / "squashfs-root"
    for library, remaining in [("libcouch_core_ext.so", "RsCore"), ("librs_core_ext.so", "CouchCore")]:
        path = app / "usr/bin" / library
        path.rename(Path(temp) / library)
        results.append(check(f"without {library}", [app / "AppRun"], [remaining]))
        (Path(temp) / library).rename(path)
print(f"Linux self-checks: {sum(results)} passed, {results.count(False)} failed, 0 skipped")
sys.exit(0 if all(results) else 1)
PY
