#!/usr/bin/env python3
"""Check the dynamic dependencies and required symbol versions of shipped ELF files."""
import os
from pathlib import Path
import re
import subprocess
import sys

LIMITS = {"GLIBC": (2, 35), "GLIBCXX": (3, 4, 30), "CXXABI": (1, 3, 13)}
LIBRARIES = {"libc.so.6", "ld-linux-x86-64.so.2", "libm.so.6", "libgcc_s.so.1", "libstdc++.so.6"}


def inspect(path):
    report = subprocess.check_output(["readelf", "-WdV", path], text=True, env=dict(os.environ, LC_ALL="C"))
    needed = set(re.findall(r"\(NEEDED\).*?\[(.*?)\]", report))
    versions = {}
    errors = sorted(needed - LIBRARIES)
    # Definitions describe symbols provided by the file. Only needs constrain the host.
    needs = report.partition("Version needs section")[2]
    for name in re.findall(r"Name: (\S+)", needs):
        family, _, value = name.partition("_")
        if family == "GCC":
            continue
        if family not in LIMITS or not re.fullmatch(r"\d+(?:\.\d+)*", value):
            errors.append(name)
            continue
        version = tuple(map(int, value.split(".")))
        versions[family] = max(versions.get(family, ()), version)
        if version > LIMITS[family]:
            errors.append(name)
    if errors:
        hint = " Rebuild with scripts/build-linux-adapter.sh." if path.name == "librs_core_ext.so" else ""
        raise SystemExit(f"{path}: unsupported Linux dependencies: {', '.join(errors)}.{hint}")
    print(path.name, *sorted(needed), *(f"{key}_{'.'.join(map(str, version))}" for key, version in versions.items()))


for argument in sys.argv[1:]:
    inspect(Path(argument))
