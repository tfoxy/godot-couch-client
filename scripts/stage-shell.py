#!/usr/bin/env python3
"""Stage the shell project and record the exact Scenewire scripts it uses."""
import hashlib
import json
from pathlib import Path
import shutil
import sys


def main():
    source = Path(__file__).resolve().parents[1] / "shell"
    receiver, project = map(Path, sys.argv[1:])
    for path in sorted((source / "trust").glob("*.json")):
        try:
            json.loads(path.read_text(encoding="utf-8"))
        except ValueError as exc:
            raise SystemExit(f"Invalid shell trust resource {path.name}: {exc}") from exc
    project.mkdir(parents=True, exist_ok=True)
    for name in ("project.godot", "shell.gd", "shell.tscn", "export_presets.cfg"):
        shutil.copy2(source / name, project / name)
    for name in ("api", "packs", "render_stream", "trust"):
        shutil.copytree(
            source / name, project / "shell" / name,
            ignore=shutil.ignore_patterns("*.uid", "*.import"),
        )
    hashes = {}
    for script in sorted(receiver.glob("*.gd")):
        copy = project / "shell/render_stream" / script.name
        shutil.copy2(script, copy)
        hashes[script.name] = hashlib.sha256(copy.read_bytes()).hexdigest()
    (project.parent / "receiver-sources.json").write_text(json.dumps(hashes, indent=2) + "\n")


if __name__ == "__main__":
    main()
