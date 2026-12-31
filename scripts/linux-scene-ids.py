#!/usr/bin/env python3
"""Fill missing node IDs before Godot can assign random ones during Linux export."""
import hashlib
from pathlib import Path
import re
import sys


def stamp(scene, relative_path):
    text = scene.read_text()
    used = set(map(int, re.findall(r"^\[node .*? unique_id=(\d+)", text, re.M)))

    def node(match):
        header = match[0]
        if " unique_id=" in header:
            return header
        parent = re.search(r' parent="([^"]*)"', header)
        path = (parent[1] + "/" if parent else "") + match[1]
        key = f"{relative_path}:{path}".encode()
        identifier = int.from_bytes(hashlib.sha256(key).digest()[:4], "big") & 0x7fffffff
        while not identifier or identifier in used:
            identifier = (identifier + 1) & 0x7fffffff
        used.add(identifier)
        return f"{header[:-1]} unique_id={identifier}]"

    scene.write_text(re.sub(r'^\[node name="([^"]+)".*\]$', node, text, flags=re.M))


project = Path(sys.argv[1])
for source in project.rglob("*.tscn"):
    stamp(source, source.relative_to(project))
