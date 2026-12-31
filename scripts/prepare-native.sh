#!/usr/bin/env bash
# Produce a local distribution without the editor projects, demo or signing inputs.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ $# == 0 || ( $# == 1 && $1 == --debug ) ]] || { echo "usage: $0 [--debug]" >&2; exit 2; }
export COUCHCLIENT_LAYERED=1
[[ -z "${COUCHCLIENT_ANDROID_ARGS:-}" ]] || {
  echo 'COUCHCLIENT_ANDROID_ARGS is for device checks. Unset it to prepare files for others.' >&2; exit 1;
}
scripts/build-android-shell.sh "$@"
scripts/build-windows-shell.sh
scripts/build-linux-shell.sh
python3 - <<'PY'
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
import zipfile

root = Path("build")
windows = root / "windows"
output = root / "native"
if output.is_symlink():
    raise SystemExit("Refusing linked native distribution directory")
with tempfile.TemporaryDirectory(dir=root) as scratch:
    folder = Path(scratch) / "native"
    folder.mkdir()
    shutil.copyfile(root / "shell.apk", folder / "couch-client-arm64.apk")
    with zipfile.ZipFile(folder / "couch-client-windows-x86_64.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for name in ("shell.exe", "shell.pck", "couch_core_ext.dll", "rs_core_ext.dll"):
            archive.write(windows / name, name)
        for notice in sorted((windows / "legal").rglob("*")):
            if notice.is_file():
                archive.write(notice, notice.relative_to(windows))
        members = sorted(archive.namelist())
    linux = root / "linux"
    shutil.copy(linux / "godot-couch-x86_64.AppImage", folder)
    for source, name in [(root, "android"), (windows, "windows"), (linux, "linux")]:
        report = json.loads((source / "build.json").read_text())
        if report["entry"] != "layered":
            raise SystemExit(f"Unexpected {name} entry")
        report["template"] = Path(report["template"]).name
        if name == "windows":
            report["files"] = members
        (folder / f"{name}.json").write_text(json.dumps(report, indent=2) + "\n")
    sums = []
    for file in sorted(folder.iterdir()):
        with file.open("rb") as stream:
            sums.append(f"{hashlib.file_digest(stream, 'sha256').hexdigest()}  {file.name}\n")
    (folder / "SHA256SUMS").write_text("".join(sums), encoding="ascii")
    if output.exists():
        output.rename(Path(scratch) / "previous")
    folder.rename(output)
print(f"Prepared local native builds in {output}")
PY
