#!/usr/bin/env python3
"""Check that shell staging refuses malformed trust resources and stages the legal files."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    repo = Path(__file__).resolve().parents[1]
    scratch = repo / ".local"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="stage-trust.", dir=scratch) as folder:
        fixture = Path(folder)
        (fixture / "scripts").mkdir()
        receiver = fixture / "scenewire/render-stream/receiver"
        receiver.mkdir(parents=True)
        legal_roots = {"": fixture, "scenewire": fixture / "scenewire"}
        for folder, root in legal_roots.items():
            for name in ("LICENSE", "NOTICE"):
                (root / name).write_text(f"{folder or 'client'} {name}\n", encoding="utf-8")
        stage = fixture / "scripts/stage-shell.py"
        shutil.copy2(repo / "scripts/stage-shell.py", stage)
        shutil.copytree(repo / "shell", fixture / "shell")
        trust = fixture / "shell/trust"
        cases = [
            ("committed resources", {}),
            ("missing pins", {"pinned.json": None}),
            ("missing revocations", {"revoked.json": None}),
            ("invalid JSON", {"pinned.json": "{broken"}),
            ("publishers array", {"pinned.json": '{"publishers":[]}'}),
            ("uppercase revocation", {"revoked.json": '{"fingerprints":["' + "A" * 64 + '"]}'}),
            ("invalid publisher ID", {"pinned.json": '{"publishers":{"-id":{"name":"Test","fingerprints":[]}}}'}),
            ("extra pin field", {"pinned.json": '{"publishers":{},"extra":true}'}),
        ]
        passed = 0
        for index, (name, files) in enumerate(cases):
            for filename, contents in files.items():
                if contents is None:
                    (trust / filename).unlink()
                else:
                    (trust / filename).write_text(contents, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, stage, receiver, fixture / f"project-{index}"],
                capture_output=True, text=True, timeout=20,
            )
            legal = fixture / f"project-{index}/legal"
            staged = all(
                (legal / folder / name).read_bytes() == (root / name).read_bytes()
                for folder, root in legal_roots.items() for name in ("LICENSE", "NOTICE")
            ) if result.returncode == 0 else False
            ok = staged if not files else (
                result.returncode != 0 and f"Invalid shell trust resource {next(iter(files))}" in result.stderr
            )
            print(f"{'PASS ' if ok else 'FAIL '} {name}")
            if not ok:
                print(f"  exit {result.returncode}: {result.stderr.strip()}")
            passed += ok
            for filename in files:
                shutil.copy2(repo / "shell/trust" / filename, trust / filename)
        for folder, root in legal_roots.items():
            for name in ("LICENSE", "NOTICE"):
                label = f"missing {folder or 'client'} {name}"
                saved = (root / name).read_bytes()
                (root / name).unlink()
                result = subprocess.run(
                    [sys.executable, stage, receiver, fixture / f"project-{label.replace(' ', '-')}"],
                    capture_output=True, text=True, timeout=20,
                )
                (root / name).write_bytes(saved)
                ok = result.returncode != 0 and f"Missing {root / name}" in result.stderr
                print(f"{'PASS ' if ok else 'FAIL '} {label}")
                if not ok:
                    print(f"  exit {result.returncode}: {result.stderr.strip()}")
                passed += ok
                cases.append((label, None))
        print(f"Shell staging cases: {passed} passed, {len(cases) - passed} failed, 0 skipped")
        return int(passed != len(cases))


if __name__ == "__main__":
    sys.exit(main())
