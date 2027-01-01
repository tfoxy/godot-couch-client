#!/usr/bin/env python3
"""Find literal player-facing text in shell scenes, scripts and web templates."""
import argparse
from html.parser import HTMLParser
from pathlib import Path
import re
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PROPERTIES = ("text", "title", "tooltip_text", "placeholder_text", "accessibility_name",
              "accessibility_description", "ok_text", "cancel_text", "message")
PROPERTY = r"(?:" + "|".join(PROPERTIES) + r")"
STRING = r'''(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')'''
SCENE = re.compile(rf"^({PROPERTY})\s*=\s*({STRING})\s*$", re.M)
ASSIGNMENT = re.compile(rf"\b{PROPERTY}(?:\s*:\s*\w+)?\s*(?::=|\+=|=(?!=))\s*(.*)")
GD_LITERAL = re.compile(rf"(?:^|\belse\s+)({STRING})")
WEB_LITERAL = re.compile(rf"(?:^|[?:]|\?\?|\|\|)\s*({STRING}|`[^`]*`)\s*(?=:|$)")
ATTRIBUTES = {"aria-label", "aria-description", "aria-valuetext", "title", "alt", "placeholder", "label"}
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}

# Exact exceptions, scoped to their source rather than allowing a word everywhere.
ALLOW = {
    ("shell/session/panel.gd", "[color=#%s]%s[/color] %s"): "BBCode formatting of a heading and help text.",
    ("shell/self_check.gd", "Godot Couch"): "Window name for the debug self-check.",
    ("web/index.html", "Couch Client"): "Application name.",
    ("web/hosted.html", "Couch Client"): "Application name.",
    ("web/fixture.html", "Couch Client"): "Application name.",
    ("web/src/FixtureView.vue", "Fixture game"): "Simulated host's game name.",
    ("web/src/FixtureView.vue", "Game controls"): "Simulated host's accessible game controls.",
    ("web/src/FixtureView.vue", "Select tile ${tile}"): "Simulated host's accessible game action.",
}


def meaningful(value):
    # Punctuation, whitespace, formatting placeholders, and symbols carry no words.
    value = re.sub(r"\\[nrt]|%(?:\.\*)?[sdif]", "", value)
    return any(char.isalpha() for char in value)


# A fork words its own code as it likes.
FORKS = ("shell/extensions/", "web/src/extensions/")


def inspect(root):
    errors = []

    def report(path, line, value):
        if meaningful(value) and (path, value) not in ALLOW and not path.startswith(FORKS):
            errors.append(f"{path}:{line}: visible literal {value!r}")

    for path in sorted((root / "shell").rglob("*.tscn")):
        source = path.read_text(encoding="utf-8")
        offset = 0
        for section in re.split(r"(?=^\[)", source, flags=re.M):
            for match in SCENE.finditer(section):
                prop, value = match.groups()
                if not re.search(rf'^metadata/{prop}_key = "[a-z0-9_.]+"$', section, re.M):
                    report(path.relative_to(root).as_posix(), offset + section[:match.start()].count("\n") + 1, value[1:-1])
            offset += section.count("\n")
    for path in sorted((root / "shell").rglob("*.gd")):
        for line, source in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            # Match strings first, so a '#' in a string does not start a comment.
            source = re.sub(rf"{STRING}|#.*$", lambda m: "" if m[0].startswith("#") else m[0], source)
            match = ASSIGNMENT.search(source)
            if match:
                for literal in GD_LITERAL.finditer(match[1]):
                    report(path.relative_to(root).as_posix(), line, literal[1][1:-1])

    class Template(HTMLParser):
        def __init__(self, path):
            super().__init__(convert_charrefs=True)
            self.path = path
            self.html_entry = path.endswith(".html")
            self.stack = []

        def literal(self, value):
            report(self.path, self.getpos()[0], value.strip())

        def expression(self, value):
            # Direct literals and quoted conditional branches in visible bindings.
            for match in WEB_LITERAL.finditer(value):
                self.literal(match[1][1:-1])

        def handle_starttag(self, tag, attrs):
            attrs = dict(attrs)
            for attr, value in attrs.items():
                if value is None:
                    continue
                if attr in ATTRIBUTES:
                    generated = self.html_entry and attr in {"aria-label", "placeholder"} and attrs.get("data-text-" + attr)
                    if not generated:
                        self.literal(value)
                elif attr == "v-text" or (attr.startswith((":", "v-bind:"))
                        and attr.removeprefix(":").removeprefix("v-bind:") in ATTRIBUTES):
                    self.expression(value)
                elif attr == "value" and tag == "input" and attrs.get("type") in {"submit", "reset", "button"}:
                    self.literal(value)
                elif attr == "content" and tag == "meta" and attrs.get("name") == "description":
                    self.literal(value)
            if tag not in VOID:
                self.stack.append((tag, attrs))

        def handle_startendtag(self, tag, attrs):
            self.handle_starttag(tag, attrs)
            if tag not in VOID:
                self.handle_endtag(tag)

        def handle_endtag(self, tag):
            for index in range(len(self.stack) - 1, -1, -1):
                if self.stack[index][0] == tag:
                    del self.stack[index:]
                    break

        def handle_data(self, data):
            if self.stack:
                tag, attrs = self.stack[-1]
                if tag in {"script", "style"} or (self.html_entry and attrs.get("data-text")):
                    return
            for match in re.finditer(r"\{\{(.*?)\}\}|([^{}]+)", data, re.S):
                if match[1] is not None:
                    self.expression(match[1])
                else:
                    self.literal(match[2])

    web = root / "web"
    # Built pages, dependencies, and standalone test harnesses are outside the UI source.
    pages = sorted((*web.glob("*.html"), *(web / "hosted").glob("*.html"), *(web / "src").rglob("*.vue")))
    for path in pages:
        Template(path.relative_to(root).as_posix()).feed(path.read_text(encoding="utf-8"))
    return errors


class VisibleTexts(unittest.TestCase):
    def test_client_sources(self):
        self.assertEqual(inspect(ROOT), [])

    def test_literal_surfaces(self):
        (ROOT / ".local").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / ".local") as directory:
            root = Path(directory)
            files = {
                "shell/ui/example.tscn": '[node name="Label" type="Label"]\ntext = "Uncatalogued"\n'
                    '[node name="Other" type="Label"]\ntext = "Fallback"\nmetadata/text_key = "example.key"\n'
                    'accessibility_description = "Read me"\n',
                "shell/ui/example.gd": 'label.text = "Uncatalogued"\nlabel.tooltip_text = "Hint"\n'
                    '# label.text = "Comment"\nlabel.text = Texts.t("example.key")\n'
                    'label.text = name if ready else "Waiting"\n',
                "web/src/Example.vue": '<template><button title="Hint" :aria-label="\'Name\'">Uncatalogued</button>'
                    '<span>{{ \'Read me\' }}</span><span>{{ t("example.key") }}</span>'
                    '<span>{{ ready ? \'Ready\' : \'Waiting\' }}</span>'
                    '<span data-text="example.key">Vue literal</span></template>'
                    '<script>const word = "code"</script><style>body { color: red }</style>',
                "web/index.html": '<html><title data-text="example.key">Fallback</title>'
                    '<input placeholder="Hint" title="Invalid marker" data-text-title="example.key"/>'
                    '<button>Uncatalogued</button></html>',
            }
            for file, content in files.items():
                path = root / file
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content, encoding="utf-8")
            errors = inspect(root)
            self.assertEqual(len(errors), 15, errors)
            for path in files:
                self.assertTrue(any(error.startswith(path + ":") for error in errors), errors)
            self.assertFalse(any("Fallback" in error or "Comment" in error for error in errors), errors)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, help="Check another source tree using the same rules")
    args = parser.parse_args()
    if args.root:
        errors = inspect(args.root)
        print("\n".join(errors) if errors else "No visible literals outside the catalogue")
        print(f"{len(errors)} visible literal violations")
        sys.exit(bool(errors))
    unittest.main(argv=[sys.argv[0]])
