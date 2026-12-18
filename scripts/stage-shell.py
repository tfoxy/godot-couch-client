#!/usr/bin/env python3
"""Stage the shell project and record the exact Scenewire scripts it uses."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys


def valid_fingerprints(values):
    return isinstance(values, list) and all(
        isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) for value in values
    )


def valid_publishers(publishers):
    return isinstance(publishers, dict) and all(
        re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", publisher_id)
        and isinstance(pin, dict)
        and pin.keys() == {"name", "fingerprints"}
        and isinstance(pin["name"], str)
        and valid_fingerprints(pin["fingerprints"])
        for publisher_id, pin in publishers.items()
    )


def require_trust_resource(path, key, validate):
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise SystemExit(f"Invalid shell trust resource {path.name}: {exc}") from exc
    if not isinstance(data, dict) or data.keys() != {key} or not validate(data[key]):
        raise SystemExit(f"Invalid shell trust resource {path.name}: invalid {key} schema")


def stage_legal(sources, target):
    """Copy each LICENSE and NOTICE that covers the shell's code into the staged project."""
    for folder, root in sources:
        for name in ("LICENSE", "NOTICE"):
            path = root / name
            if not path.is_file():
                raise SystemExit(f"Missing {path}: shell builds must ship it")
            (target / folder).mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, target / folder / name)


def main():
    source = Path(__file__).resolve().parents[1] / "shell"
    receiver, project = map(Path, sys.argv[1:])
    # Keep the build-time schema aligned with the shell's TrustStore.
    require_trust_resource(source / "trust/pinned.json", "publishers", valid_publishers)
    require_trust_resource(source / "trust/revoked.json", "fingerprints", valid_fingerprints)
    project.mkdir(parents=True, exist_ok=True)
    # Exported through the presets' include filter; receiver is <scenewire>/render-stream/receiver.
    stage_legal([("", source.parent), ("scenewire", receiver.resolve().parents[1])], project / "legal")
    for name in ("project.godot", "shell.gd", "shell.tscn", "export_presets.cfg"):
        shutil.copy2(source / name, project / name)
    for name in ("api", "net", "packs", "render_stream", "storage", "trust", "ui"):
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
