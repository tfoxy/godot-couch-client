#!/usr/bin/env python3
"""Check shell staging of trust resources, the core extension and legal files."""
from pathlib import Path
import os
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
        shutil.copytree(repo / "shell", fixture / "shell",
                        ignore=shutil.ignore_patterns("build", ".godot"))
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
            project = fixture / f"project-{index}"
            descriptor = project / "core_ext/couch_core.gdextension"
            staged = staged and (project / "shell/session/entry.gd").is_file() and descriptor.is_file() and (
                descriptor.read_bytes() == (fixture / "shell/core_ext/couch_core.gdextension").read_bytes()
                and not (project / "core_ext/build").exists()
                and not (project / ".godot/extension_list.cfg").exists()
            )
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
        # 6 is DisplayServer.SCREEN_SENSOR. Without the line Godot fixes the app to landscape.
        for option, wanted in (("--layered", ["window/handheld/orientation=6"]), ("--legacy", [])):
            project = fixture / f"project-orientation{option}"
            result = subprocess.run([sys.executable, stage, receiver, project, option],
                                    capture_output=True, text=True, timeout=20)
            found = [line for line in (project / "project.godot").read_text(encoding="utf-8").splitlines()
                     if "handheld/orientation" in line] if result.returncode == 0 else None
            ok = found == wanted
            label = f"screen orientation {option}"
            print(f"{'PASS ' if ok else 'FAIL '} {label}")
            if not ok:
                print(f"  exit {result.returncode}: {found} {result.stderr.strip()}")
            passed += ok
            cases.append((label, None))
        for flags, wanted in (([], False), (["--debug-checks"], True)):
            project = fixture / f"project-checks{len(flags)}"
            result = subprocess.run([sys.executable, stage, receiver, project, *flags],
                                    capture_output=True, text=True, timeout=20)
            ok = (result.returncode == 0
                  and (project / "shell/scan/camera.gd").is_file()
                  and (project / "shell/scan/camera_check_boot.gd").is_file() == wanted
                  and any((project / "shell/scan").glob("camera_check*")) == wanted
                  and ("camera_check_boot.gd" in (project / "project.godot").read_text(encoding="utf-8")) == wanted)
            label = f"camera check {'staged for debug' if wanted else 'left out'}"
            print(f"{'PASS ' if ok else 'FAIL '} {label}")
            if not ok:
                print(f"  exit {result.returncode}: {result.stderr.strip()}")
            passed += ok
            cases.append((label, None))
        # A fork's folder is staged with the app; without one the app has none.
        own = fixture / "shell/extensions"
        shutil.rmtree(own, ignore_errors=True)
        for wanted in (False, True):
            if wanted:
                own.mkdir()
                (own / "extension.gd").write_text("extends Node\n", encoding="utf-8")
            project = fixture / f"project-extension-{wanted}"
            result = subprocess.run([sys.executable, stage, receiver, project],
                                    capture_output=True, text=True, timeout=20)
            ok = (result.returncode == 0 and (project / "shell/extensions").exists() == wanted
                  and (project / "shell/extensions/extension.gd").is_file() == wanted)
            label = f"fork's extensions folder {'staged' if wanted else 'absent'}"
            print(f"{'PASS ' if ok else 'FAIL '} {label}")
            if not ok:
                print(f"  exit {result.returncode}: {result.stderr.strip()}")
            passed += ok
            cases.append((label, None))
        build = fixture / "shell/core_ext/build"
        for path in ("libcouch_core_ext.so", "THIRD_PARTY_LICENSES.txt", "android/arm64/libcouch_core_ext.so",
                     "windows/x86_64/couch_core_ext.dll", "build.json"):
            entry = build / path
            entry.parent.mkdir(parents=True, exist_ok=True)
            entry.write_text(path + "\n", encoding="utf-8")
        project = fixture / "project-linux"
        result = subprocess.run([sys.executable, stage, receiver, project], capture_output=True,
                                text=True, timeout=20)
        output = project / "core_ext/build"
        notices = project / "legal/core_ext/THIRD_PARTY_LICENSES.txt"
        listing = project / ".godot/extension_list.cfg"
        ok = (result.returncode == 0 and output.is_dir()
              and sorted(p.name for p in output.iterdir()) == ["libcouch_core_ext.so"]
              and (output / "libcouch_core_ext.so").read_bytes() == (build / "libcouch_core_ext.so").read_bytes()
              and notices.is_file() and notices.read_bytes() == (build / "THIRD_PARTY_LICENSES.txt").read_bytes()
              and listing.is_file() and listing.read_text().splitlines() == ["res://core_ext/couch_core.gdextension"])
        print(f"{'PASS ' if ok else 'FAIL '} Linux core extension staging")
        if not ok:
            print(f"  exit {result.returncode}: {result.stderr.strip()}")
        passed += ok
        cases.append(("Linux core extension staging", None))
        for platform, feature, library in (
            ("android", "android.arm64", "android/arm64/libcouch_core_ext.so"),
            ("windows", "windows.x86_64", "windows/x86_64/couch_core_ext.dll"),
        ):
            target = (build / library).parent
            (target / "THIRD_PARTY_LICENSES.txt").write_text(f"{platform} notices\n", encoding="utf-8")
            (target / "inspection.txt").write_text("binary inspection\n", encoding="utf-8")
            project = fixture / f"project-{platform}"
            result = subprocess.run([sys.executable, stage, receiver, project, "--core-target", platform],
                                    capture_output=True, text=True, timeout=20)
            descriptor = project / "core_ext/couch_core.gdextension"
            output = project / "core_ext/build"
            notices = project / "legal/core_ext/THIRD_PARTY_LICENSES.txt"
            ok = (result.returncode == 0
                  and [p for p in descriptor.read_text().splitlines() if p.startswith(("linux.", "android.", "windows."))]
                  == [f'{feature} = "build/{library}"']
                  and sorted(str(p.relative_to(output)) for p in output.rglob("*") if p.is_file()) == [library]
                  and (output / library).read_bytes() == (build / library).read_bytes()
                  and notices.read_bytes() == (target / notices.name).read_bytes()
                  and not (project / ".godot/extension_list.cfg").exists())
            label = f"{platform} core extension staging"
            print(f"{'PASS ' if ok else 'FAIL '} {label}")
            if not ok:
                print(f"  exit {result.returncode}: {result.stderr.strip()}")
            passed += ok
            cases.append((label, None))
            for name in (Path(library).name, "THIRD_PARTY_LICENSES.txt"):
                path = target / name
                saved = path.read_bytes()
                path.unlink()
                result = subprocess.run([sys.executable, stage, receiver, fixture / f"project-{platform}-missing-{name}",
                                         "--core-target", platform], capture_output=True, text=True, timeout=20)
                path.write_bytes(saved)
                ok = result.returncode != 0 and f"Missing {path}" in result.stderr
                label = f"missing {platform} {name}"
                print(f"{'PASS ' if ok else 'FAIL '} {label}")
                if not ok:
                    print(f"  exit {result.returncode}: {result.stderr.strip()}")
                passed += ok
                cases.append((label, None))
        for platform in ("linux", "windows"):
            project = fixture / f"desktop-export-{platform}"
            result = subprocess.run([sys.executable, stage, receiver, project,
                                     "--core-target", platform, "--desktop-export"],
                                    capture_output=True, text=True, timeout=20,
                                    env={**os.environ, "COUCHCLIENT_VERSION_NAME": "1.2.3-test"})
            ok = result.returncode == 0
            if ok:
                settings = (project / "project.godot").read_text()
                ok = ('config/version="1.2.3-test"' in settings
                      and 'run/main_scene="res://desktop_boot.tscn"' in settings
                      and (project / "self_check.gd").is_file()
                      and (project / "shell.tscn").read_bytes() == (fixture / "shell/session/entry.tscn").read_bytes())
                brand = "Godot Couch" if platform == "linux" else "Couch Client"
                ok = ok and f'"{brand} %s"' in (project / "shell/ui/connection_help.gd").read_text()
            label = f"{platform} desktop export staging"
            print(f"{'PASS ' if ok else 'FAIL '} {label}")
            if not ok:
                print(f"  exit {result.returncode}: {result.stderr.strip()}")
            passed += ok
            cases.append((label, None))
        for name, mode, flags, entry in [
            ("default", None, [], "session/entry"),
            ("legacy environment", "0", [], "shell"),
            ("explicit legacy", "1", ["--legacy"], "shell"),
            ("explicit layered", "0", ["--layered"], "session/entry"),
            ("invalid entry", "other", [], None),
        ]:
            env = dict(os.environ)
            env.pop("COUCHCLIENT_LAYERED", None)
            if mode is not None:
                env["COUCHCLIENT_LAYERED"] = mode
            project = fixture / name
            result = subprocess.run([sys.executable, stage, receiver, project, *flags],
                                    capture_output=True, text=True, timeout=20, env=env)
            ok = result.returncode != 0 if entry is None else result.returncode == 0 and all(
                (project / f"shell.{suffix}").read_bytes() == (fixture / f"shell/{entry}.{suffix}").read_bytes()
                for suffix in ("gd", "tscn")
            )
            print(f"{'PASS ' if ok else 'FAIL '} {name}")
            passed += ok
            cases.append((name, None))
        print(f"Shell staging cases: {passed} passed, {len(cases) - passed} failed, 0 skipped")
        return int(passed != len(cases))


if __name__ == "__main__":
    sys.exit(main())
