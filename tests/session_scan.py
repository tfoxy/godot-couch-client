#!/usr/bin/env python3
"""Fails when the session panel writes a colour, font size, margin or minimum size
as a literal. Those come from the theme's `Couch` values.

usage: session_scan.py [repository]
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

FILES = (
    "shell/session/panel.gd",
    "shell/session/panel.tscn",
    "shell/session/profile_fields.gd",
    "shell/session/setting_kinds.gd",
    "shell/session/setting_row.gd",
    "shell/ui/confirm_dialog.gd",
    "shell/ui/confirm_dialog.tscn",
)
# The entry scene holds other screens too; only these nodes belong to the panel.
ENTRY = "shell/session/entry.tscn"
ENTRY_NODES = ("Settings", "Panel")

# A number that is a value by itself: not part of a name, not a factor or a divisor,
# and above 1, which rounding uses.
NUMBER = r"(?<![\w.])(?<![*/] )(?:[2-9]|[1-9]\d+|\d+\.\d*[1-9]\d*)(?![\w.])"
RULES = (
    ("colour", r"\bColor8?\s*\(\s*[-\d.\"']|\bColor\.[A-Z][A-Z_]+\b|\bColor\.(?:html|hex)\s*\(\s*[\"'\d]"),
    ("hex colour", r"#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6})\b|[\"']#[0-9a-fA-F]{3,4}[\"']"),
    ("font size", r"font_sizes?(?:/\w+)?[\"']?\s*(?:[,=]|:=)\s*[1-9]"),
    ("margin", r"(?:margin|separation)\w*[\"']?\s*(?:[,=]|:=)\s*-?[1-9]"),
    ("margin", r"\boffset_(?:left|top|right|bottom)\s*=\s*-?[1-9]"),
    ("margin", r"theme_override_constants/\w+\s*=\s*-?[1-9]"),
    ("margin", r"\b_margins\([^)]*" + NUMBER),
    ("minimum size", r"custom_minimum_size(?:\.[xy])?\s*=.*?" + NUMBER),
)


def lines_of(root: Path, name: str):
    for number, line in enumerate((root / name).read_text().splitlines(), 1):
        yield number, line


def entry_lines(root: Path):
    inside = False
    for number, line in lines_of(root, ENTRY):
        if line.startswith("["):
            inside = any(line.startswith(f'[node name="{node}" ') and 'parent="."' in line for node in ENTRY_NODES)
        if inside:
            yield number, line


def literals(lines):
    for number, line in lines:
        code = line.strip()
        if code.startswith(("#", ";")):
            continue
        for kind, rule in RULES:
            if re.search(rule, code):
                yield number, kind, code
                break


def scan(root: Path) -> list[str]:
    found = [f"{name}:{number}: literal {kind}: {code}" for name in FILES
             for number, kind, code in literals(lines_of(root, name))]
    found += [f"{ENTRY}:{number}: literal {kind}: {code}" for number, kind, code in literals(entry_lines(root))]
    return found


# What the rules must report, and what they must leave alone.
PLANTED = (
    "var tint := Color(1, 0, 0)",
    'label.modulate = Color("ff0000")',
    "dim.color = Color.RED",
    'text = "[color=#ff0000]"',
    'label.add_theme_font_size_override("font_size", 14)',
    "theme_override_font_sizes/font_size = 26",
    'box.add_theme_constant_override("separation", 10)',
    "offset_left = 8.0",
    "_margins(%Header, 12, 0)",
    "button.custom_minimum_size = Vector2(0, 44)",
    "value.custom_minimum_size.x = 120",
)
ALLOWED = (
    'var color := get_theme_color("accent", "Couch")',
    '"#" + get_theme_color(name, "Couch").to_html(false)',
    'box.add_theme_constant_override("separation", 0)',
    "%Close.custom_minimum_size = Vector2(touch, touch)",
    "custom.custom_minimum_size.x = ceilf(width) + 1",
    "%Panel.custom_minimum_size.x = minf(_size(\"dialog\"), area.x - margin * 2)",
    '_margins(%Header, _size("space_3"), 0)',
    'var font_size := label.get_theme_font_size("font_size")',
)


def main() -> int:
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
    missed = [line for line in PLANTED if not list(literals([(1, line)]))]
    refused = [line for line in ALLOWED if list(literals([(1, line)]))]
    found = scan(root)
    for line in missed:
        print(f"FAIL the scan misses: {line}", file=sys.stderr)
    for line in refused:
        print(f"FAIL the scan refuses: {line}", file=sys.stderr)
    for line in found:
        print(f"FAIL {line}", file=sys.stderr)
    failed = len(missed) + len(refused) + len(found)
    cases = len(PLANTED) + len(ALLOWED) + len(FILES) + 1
    print(f"Session literal scan: {cases - failed} passed, {failed} failed, 0 skipped")
    return int(failed > 0)


if __name__ == "__main__":
    sys.exit(main())
