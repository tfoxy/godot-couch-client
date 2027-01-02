#!/usr/bin/env python3
"""The committed design outputs match design/, and the colour pairs the clients use stay readable."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
GENERATOR = REPO / "scripts/generate-design.py"
TOKENS = json.loads((REPO / "design/tokens.json").read_text(encoding="utf-8"))
FIXED_OUTPUTS = ["web/src/tokens.css", "web/src/icons.ts", "shell/ui/theme.tres"]
ICONS = ["session", "performance", "display", "controls", "sound", "readability", "advanced",
         "settings", "close", "info", "left", "right", "resume", "warning", "share", "add-to-home"]
# Foreground on each background it is drawn over, and the WCAG ratio it must reach.
CONTRAST = [
    (4.5, "text", ["ground", "surface", "raised", "selected"]),
    (4.5, "muted", ["ground", "surface", "raised"]),
    (4.5, "accent", ["surface", "raised", "selected"]),
    (4.5, "on-accent", ["accent"]),
    (4.5, "all-seats", ["all-seats-back"]),
    (4.5, "danger", ["surface", "raised", "danger-back"]),
    (3.0, "edge", ["surface", "raised"]),
]


def outputs(root):
    svgs = sorted(path.relative_to(root).as_posix() for path in (root / "shell/ui/icons").glob("*.svg"))
    return {name: (root / name).read_bytes() for name in [*FIXED_OUTPUTS, *svgs] if (root / name).is_file()}


def generate(root, *options):
    return subprocess.run([sys.executable, str(GENERATOR), "--root", str(root), *options],
                          capture_output=True, text=True)


def contrast(colors, foreground, background):
    """The WCAG ratio of two colours. Luminance says nothing about a see-through colour, so refuse one."""
    for name in (foreground, background):
        if len(colors[name]) == 9 and not colors[name].endswith("ff"):
            raise ValueError(f"{name} must be opaque to have a contrast: {colors[name]}")
    light, dark = sorted((luminance(colors[name]) for name in (foreground, background)), reverse=True)
    return (light + 0.05) / (dark + 0.05)


def luminance(color):
    channels = [int(color[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    red, green, blue = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


class DesignOutputs(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        shutil.copytree(REPO / "design", self.root / "design")

    def copy_outputs(self):
        for name, data in outputs(REPO).items():
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_bytes(data)

    def test_committed_outputs_are_what_the_sources_generate(self):
        result = generate(self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        fresh, committed = outputs(self.root), outputs(REPO)
        self.assertEqual(sorted(fresh), sorted(committed))
        self.assertEqual(sorted(fresh), sorted([*FIXED_OUTPUTS, *(f"shell/ui/icons/{n}.svg" for n in ICONS)]))
        for name, data in fresh.items():
            with self.subTest(name):
                self.assertEqual(committed[name], data)

    def test_check_fails_on_a_changed_value_and_writes_nothing(self):
        self.copy_outputs()
        result = generate(self.root, "--check")
        self.assertEqual(result.returncode, 0, result.stderr)
        tokens = json.loads(json.dumps(TOKENS))
        tokens["size"]["row"] += 1
        (self.root / "design/tokens.json").write_text(json.dumps(tokens), encoding="utf-8")
        before = outputs(self.root)
        result = generate(self.root, "--check")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("Out of date: web/src/tokens.css", result.stderr)
        self.assertIn("Out of date: shell/ui/theme.tres", result.stderr)
        self.assertEqual(outputs(self.root), before)

    def test_the_icon_line_width_reaches_every_drawing(self):
        self.copy_outputs()
        tokens = json.loads(json.dumps(TOKENS))
        tokens["size"]["icon-stroke"] = 2.4
        (self.root / "design/tokens.json").write_text(json.dumps(tokens), encoding="utf-8")
        result = generate(self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ICONS:
            with self.subTest(name):
                self.assertIn(b'stroke-width="2.4"', (self.root / f"shell/ui/icons/{name}.svg").read_bytes())
        self.assertIn(b"--size-icon-stroke: 2.4px;", (self.root / "web/src/tokens.css").read_bytes())
        self.assertIn(b"Couch/constants/icon_stroke_tenths = 24", (self.root / "shell/ui/theme.tres").read_bytes())

    def write_tokens(self, **sizes):
        tokens = json.loads(json.dumps(TOKENS))
        tokens["size"].update({name.replace("_", "-"): value for name, value in sizes.items()})
        (self.root / "design/tokens.json").write_text(json.dumps(tokens), encoding="utf-8")

    def test_only_drawings_the_generator_wrote_are_removed(self):
        self.copy_outputs()
        draft = self.root / "shell/ui/icons/draft.svg"
        draft.write_bytes(b'<svg xmlns="http://www.w3.org/2000/svg">\r\n<!-- by hand -->\r\n</svg>\r\n')
        obsolete = self.root / "shell/ui/icons/obsolete.svg"
        obsolete.write_bytes((self.root / "shell/ui/icons/close.svg").read_bytes())
        before = {path: path.read_bytes() for path in (draft, obsolete)}
        result = generate(self.root, "--check")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("Out of date: shell/ui/icons/obsolete.svg", result.stderr)
        self.assertIn("Not written by the generator: shell/ui/icons/draft.svg", result.stderr)
        self.assertEqual({path: path.read_bytes() for path in before}, before)
        result = generate(self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Not written by the generator: shell/ui/icons/draft.svg", result.stderr)
        self.assertFalse(obsolete.exists())
        self.assertEqual(draft.read_bytes(), before[draft])

    def test_a_whole_size_reads_the_same_with_a_decimal_point(self):
        self.write_tokens(focus=2, space_1=4, icon_stroke=2)
        result = generate(self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        whole = outputs(self.root)
        self.write_tokens(focus=2.0, space_1=4.0, icon_stroke=2.0)
        result = generate(self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(outputs(self.root), whole)
        self.assertIn(b"Couch/constants/icon_stroke = 2\n", whole["shell/ui/theme.tres"])

    def test_a_fraction_is_kept_where_no_style_is_built_from_the_size(self):
        self.write_tokens(rail=128.5)
        result = generate(self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(b"--size-rail: 128.5px;", (self.root / "web/src/tokens.css").read_bytes())
        self.assertIn(b"Couch/constants/rail_tenths = 1285\n", (self.root / "shell/ui/theme.tres").read_bytes())

    def test_a_fraction_a_style_cannot_hold_is_refused(self):
        for name in ("space_1", "focus"):
            with self.subTest(name):
                self.write_tokens(**{name: 4.5})
                result = generate(self.root)
                self.assertEqual(result.returncode, 1, result.stdout)
                token = name.replace("_", "-")
                self.assertIn(f"size {token} must be a whole number", result.stderr)
                self.assertNotIn("Traceback", result.stderr)
                self.assertEqual(outputs(self.root), {})

    def test_slider_and_scroll_bar_are_as_thick_as_the_track(self):
        for track in (4, 5):
            self.write_tokens(slider_track=track)
            result = generate(self.root)
            self.assertEqual(result.returncode, 0, result.stderr)
            theme = (self.root / "shell/ui/theme.tres").read_text(encoding="utf-8")
            for box in ("slider_track", "slider_filled", "scroll", "scroll_grabber"):
                with self.subTest(box=box, track=track):
                    body = re.search(rf'id="{box}"\]\n(.*?)\n\n', theme, re.DOTALL).group(1)
                    margins = re.findall(r"content_margin_(?:top|bottom) = (\S+)", body)
                    self.assertEqual(sum(float(margin) for margin in margins), track)


class Contrast(unittest.TestCase):
    def test_colour_pairs(self):
        for minimum, foreground, backgrounds in CONTRAST:
            for background in backgrounds:
                with self.subTest(f"{foreground} on {background}"):
                    self.assertGreaterEqual(contrast(TOKENS["color"], foreground, background), minimum)

    def test_a_see_through_colour_has_no_contrast(self):
        colors = {**TOKENS["color"], "text": "#edf4f300"}
        with self.assertRaisesRegex(ValueError, "text must be opaque"):
            contrast(colors, "text", "surface")


if __name__ == "__main__":
    unittest.main()
