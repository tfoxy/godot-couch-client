#!/usr/bin/env python3
"""Stage the shell project and record the exact Scenewire scripts it uses."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


def stage_legal(sources, target):
    """Copy each LICENSE and NOTICE that covers the shell's code into the staged project."""
    for folder, root in sources:
        for name in ("LICENSE", "NOTICE"):
            path = root / name
            if not path.is_file():
                raise SystemExit(f"Missing {path}: shell builds must ship it")
            (target / folder).mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, target / folder / name)


def stage_core_extension(source, project, target, desktop_export=False):
    """Stage the extension for the editor or a single export target."""
    core = project / "core_ext"
    core.mkdir(parents=True, exist_ok=True)
    descriptor = source / "couch_core.gdextension"
    staged_descriptor = core / descriptor.name
    library_paths = {
        "linux": "build/libcouch_core_ext.so",
        "android": "build/android/arm64/libcouch_core_ext.so",
        "windows": "build/windows/x86_64/couch_core_ext.dll",
    }
    library_path = Path(library_paths[target])
    library = source / library_path
    notices = library.with_name("THIRD_PARTY_LICENSES.txt")
    if target == "linux" and not desktop_export:
        shutil.copy2(descriptor, staged_descriptor)
        if not library.is_file():
            return
    else:
        for path in (library, notices):
            if not path.is_file():
                build = "build-core-ext.sh" if target == "linux" else f"build-core-ext-{target}.sh"
                raise SystemExit(f"Missing {path}: run scripts/{build}")
        # Export the target library without loading the desktop extension in the editor.
        other_platforms = tuple(f"{platform}." for platform in library_paths if platform != target)
        staged_descriptor.write_text("\n".join(
            line for line in descriptor.read_text().splitlines()
            if not line.startswith(other_platforms)
        ).replace("linux.x86_64", "linux.release.x86_64") + "\n", encoding="utf-8")
    destination = core / library_path
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(library, destination)
    if notices.is_file():
        legal = project / "legal/core_ext"
        legal.mkdir(parents=True, exist_ok=True)
        shutil.copy2(notices, legal / notices.name)
    if target == "linux" and not desktop_export:
        # On a fresh project, Godot must load gdext at startup rather than during its editor scan.
        # Seed the same extension list that Godot writes on import.
        cache = project / ".godot"
        cache.mkdir(exist_ok=True)
        (cache / "extension_list.cfg").write_text("res://core_ext/couch_core.gdextension\n", encoding="utf-8")


def add_camera_check(project):
    """Autoload the camera check. Without --debug-checks none of its files are staged."""
    settings = project / "project.godot"
    text = settings.read_text(encoding="utf-8")
    settings.write_text(
        text + '\n[autoload]\nCameraCheck="*res://shell/scan/camera_check_boot.gd"\n', encoding="utf-8")


def stage_desktop_export(source, project, target):
    version = os.getenv("COUCHCLIENT_VERSION_NAME") or (
        "0.0.0-dev+" + subprocess.check_output(
            ["git", "-C", str(source.parent), "rev-parse", "--short", "HEAD"], text=True
        ).strip()
    )
    if not re.fullmatch(r"[0-9A-Za-z.+-]+", version):
        raise SystemExit(f"Invalid version name: {version}")
    settings = project / "project.godot"
    text = settings.read_text().replace('config/version="0.0.0"', f'config/version="{version}"')
    text = text.replace('run/main_scene="res://shell.tscn"', 'run/main_scene="res://desktop_boot.tscn"')
    # Godot opens its desktop log before any scene script runs. Self-check must leave
    # existing user data alone, even when launched directly from an export template.
    text += "\n[debug]\nfile_logging/enable_file_logging.pc=false\n"
    if target == "linux":
        report = project / "shell/ui/connection_help.gd"
        report.write_text(report.read_text().replace("Couch Client %s", "Godot Couch %s"))
        # The engine uses config/name verbatim for both X11 WM_CLASS and Wayland app_id.
        text = text.replace('config/name="Couch Client"',
                            'config/name="io.github.tfoxy.godotcouch"\n'
                            'config/use_custom_user_dir=true\nconfig/custom_user_dir_name="Godot Couch"')
        for key in ("window/size/mode", "renderer/rendering_method", "rendering_device/driver"):
            line = next(line for line in text.splitlines() if line.startswith(key + ".windows="))
            text = text.replace(line, line + "\n" + line.replace(".windows=", ".linuxbsd="))
    settings.write_text(text)
    shutil.copy2(source / "self_check.gd", project / "self_check.gd")
    (project / "desktop_boot.tscn").write_text(
        '[gd_scene load_steps=2 format=3]\n\n'
        '[ext_resource type="Script" path="res://self_check.gd" id="1"]\n\n'
        '[node name="DesktopBoot" type="Node"]\nscript = ExtResource("1")\n'
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receiver", type=Path)
    parser.add_argument("project", type=Path)
    parser.add_argument("--core-target", choices=("linux", "android", "windows"), default="linux")
    parser.add_argument("--debug-checks", action="store_true",
                        help="add the device checks a debug build starts from its user arguments")
    parser.add_argument("--desktop-export", action="store_true", help="stage a versioned desktop release")
    args = parser.parse_args()
    if args.desktop_export and (args.core_target == "android" or args.debug_checks):
        parser.error("--desktop-export requires a desktop target without device checks")
    source = Path(__file__).resolve().parents[1] / "shell"
    receiver, project = args.receiver, args.project
    project.mkdir(parents=True, exist_ok=True)
    # Exported through the presets' include filter; receiver is <scenewire>/render-stream/receiver.
    stage_legal([("", source.parent), ("scenewire", receiver.resolve().parents[1])], project / "legal")
    for name in ("project.godot", "export_presets.cfg"):
        shutil.copy2(source / name, project / name)
    for suffix in ("gd", "tscn"):
        shutil.copy2(source / "session" / f"entry.{suffix}", project / f"shell.{suffix}")
    folders = ["net", "render_stream", "scan", "storage", "ui", "session"]
    # A fork's own code, which this project does not have.
    if (source / "extensions").is_dir():
        folders.append("extensions")
    for name in folders:
        shutil.copytree(
            source / name, project / "shell" / name,
            ignore=shutil.ignore_patterns("*.uid", "*.import"),
        )
    if args.debug_checks:
        add_camera_check(project)
    else:
        for path in (project / "shell/scan").glob("camera_check*"):
            path.unlink()
    stage_core_extension(source / "core_ext", project, args.core_target, args.desktop_export)
    if args.desktop_export:
        stage_desktop_export(source, project, args.core_target)
    hashes = {}
    for script in sorted(receiver.glob("*.gd")):
        copy = project / "shell/render_stream" / script.name
        shutil.copy2(script, copy)
        hashes[script.name] = hashlib.sha256(copy.read_bytes()).hexdigest()
    (project.parent / "receiver-sources.json").write_text(json.dumps(hashes, indent=2) + "\n")


if __name__ == "__main__":
    main()
