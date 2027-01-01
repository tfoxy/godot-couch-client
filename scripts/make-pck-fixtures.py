#!/usr/bin/env python3
"""Generate small standalone PCK v3 and v4 archives for directory-check tests."""

import argparse
import hashlib
from pathlib import Path
import struct


def pack(entries, flags=2, version=3, engine=(4, 5, 1)):
    data = bytearray()
    directory = bytearray(struct.pack("<I", len(entries)))
    for path, payload, file_flags, override_offset in entries:
        raw = path.encode("utf-8")
        raw += b"\0" * (-len(raw) % 4)
        offset = len(data) if override_offset is None else override_offset
        directory.extend(struct.pack("<I", len(raw)) + raw)
        directory.extend(struct.pack("<QQ16sI", offset, len(payload), hashlib.md5(payload).digest(), file_flags))
        data.extend(payload)
    header = struct.pack("<4sIIIIIQQ64x", b"GDPC", version, *engine, flags, 104, 104 + len(data))
    return header + data + directory


def entry(path, data=b"", flags=0, offset=None):
    return path, data, flags, offset


def fixtures():
    scene = entry("packs/vector/entry.tscn", b'[gd_scene format=3]\n[node name="Vector" type="Node"]\n')
    standalone = pack([scene])
    malformed_path_length = bytearray(standalone)
    directory, = struct.unpack_from("<Q", malformed_path_length, 32)
    struct.pack_into("<I", malformed_path_length, directory + 4, 0xFFFFFFFF)
    # Keep the leading header valid apart from the magic so this tests that check alone.
    trailing_header = b"XXXX" + standalone[4:] + standalone + struct.pack("<Q4s", len(standalone), b"GDPC")
    return {
        "valid": standalone,
        "valid-engine-files": pack([
            scene,
            entry("res://.godot/imported/texture.ctex"),
            entry(".godot/exported/abc/scene.scn"),
            entry("project.binary"),
            entry(".godot/uid_cache.bin"),
            entry(".godot/global_script_class_cache.cfg", b"list=[]"),
        ]),
        "valid-v4": pack([scene], version=4, engine=(4, 8, 0)),
        "traversal": pack([entry("packs/vector/../file.txt")]),
        "out-of-prefix": pack([scene, entry("outside.txt")]),
        # The app loads its own file of this name at startup.
        "app-extension": pack([scene, entry("shell/extensions/extension.gd", b"extends Node\n")]),
        "native-extension": pack([entry("packs/vector/test.gdextension")]),
        "extension-list": pack([entry("packs/vector/extension_list.cfg")]),
        "encrypted-directory": pack([scene], flags=3),
        "sparse": pack([scene], flags=6),
        "encrypted-file": pack([entry("packs/vector/file.txt", flags=1)]),
        "removed-file": pack([entry("packs/vector/file.txt", flags=2)]),
        # Newer engines honour the delta flag whatever the header version says.
        "delta-file": pack([entry("packs/vector/file.txt", flags=4)], version=4, engine=(4, 8, 0)),
        "delta-file-v3": pack([entry("packs/vector/file.txt", flags=4)]),
        "sparse-v4": pack([scene], flags=6, version=4, engine=(4, 8, 0)),
        "duplicate": pack([scene, entry("res://packs/vector/entry.tscn")]),
        "bad-offset": pack([entry("packs/vector/file.txt", offset=2000)]),
        "bad-directory-offset": standalone[:32] + struct.pack("<Q", 2000) + standalone[40:],
        "bad-path-length": malformed_path_length,
        "trailing-header": trailing_header,
        "version-2": standalone[:4] + struct.pack("<I", 2) + standalone[8:],
        "version-5": standalone[:4] + struct.pack("<I", 5) + standalone[8:],
        "pack-class": pack([
            scene,
            entry(".godot/global_script_class_cache.cfg", b'list=[{"path":"res://packs/vector/entry.gd"}]'),
        ]),
        "double-slash": pack([entry("packs/vector//file.txt")]),
        "backslash": pack([entry("packs/vector/file\\name.txt")]),
        "nested-import": pack([entry(".godot/imported/subdir/texture.ctex")]),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    for name, data in fixtures().items():
        (args.out / f"{name}.pck").write_bytes(data)


if __name__ == "__main__":
    main()
