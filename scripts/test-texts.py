#!/usr/bin/env python3
"""The source catalogue is complete and its committed outputs match."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("generate_texts", ROOT / "scripts/generate-texts.py")
generator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generator)
validator = generator.check_texts


class Texts(unittest.TestCase):
    def setUp(self):
        (ROOT / ".local").mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=ROOT / ".local")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.folder = self.root / "design/texts"
        self.folder.mkdir(parents=True)
        self.english = {"join.title": "Choose a player", "join.devices.one": "{count} device",
                        "join.devices.other": "{count} devices"}
        self.write("en", self.english)
        source = self.root / "web/src/join.ts"
        source.parent.mkdir(parents=True)
        source.write_text("t('join.title'); plural('join.devices', 3)", encoding="utf-8")
        for entry in generator.HTML_ENTRIES:
            path = self.root / entry
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('<html lang="en"><h1 data-text="join.title">Stale</h1></html>', encoding="utf-8")

    def write(self, tag, catalogue):
        (self.folder / f"{tag}.json").write_text(json.dumps(catalogue), encoding="utf-8")

    def test_committed_catalogues(self):
        self.assertEqual(validator.validate(ROOT / "design/texts"), [])
        self.assertEqual(generator.generate(ROOT, check=True), [])

    def test_generator_and_staleness(self):
        self.write("de", {**self.english, "join.title": "<Spieler> wählen"})
        self.assertEqual(generator.generate(self.root, check=False), [])
        self.assertEqual(generator.generate(self.root, check=True), [])
        page = self.root / "web/hosted/offline-de.html"
        self.assertIn('<html lang="de"><h1 data-text="join.title">&lt;Spieler&gt; wählen</h1>', page.read_text())
        self.assertIn('Choose a player', (self.root / "web/index.html").read_text())
        self.assertIn('<Spieler> wählen', (self.root / "web/src/texts/texts-de.ts").read_text())
        self.write("de", {**self.english, "join.title": "Spieler wählen"})
        self.assertEqual(len(generator.generate(self.root, check=True)), 2)
        (self.folder / "de.json").unlink()
        self.assertEqual(len(generator.generate(self.root, check=True)), 2)
        self.assertEqual(generator.generate(self.root, check=False), [])
        self.assertFalse(page.exists())

    def test_missing_unknown_and_unused_keys(self):
        self.write("de", {"join.title": "Titel", "join.typo": "Fehler"})
        self.assertEqual(validator.validate(self.folder, english_only=True), [
            "de: missing key join.devices.one", "de: missing key join.devices.other", "de: unused key join.typo"])
        self.write("de", self.english)
        self.write("en", {**self.english, "join.unused": "Unused"})
        self.assertIn("Unused text key: join.unused", generator.check_usage(self.root, validator.read(self.folder / "en.json")))
        self.assertIn("Unknown text key: join.title", generator.check_usage(self.root, {}))

    def test_blank_duplicate_and_placeholder_errors(self):
        for text in (" ", "{wrong} devices", "{count} {count} devices", "{数} devices", "{count devices"):
            with self.subTest(text=text):
                self.write("de", {**self.english, "join.devices.other": text})
                self.assertTrue(validator.validate(self.folder, english_only=True))
        (self.folder / "de.json").write_text('{"join.title":"a","join.title":"b"}')
        self.assertIn("de: duplicate key join.title", validator.validate(self.folder, english_only=True))

    def test_required_number_forms_depend_on_language(self):
        for tag, forms in validator.FORMS.items():
            text = {"join.title": "Title"}
            text.update({f"join.devices.{form}": "{count} devices" for form in forms})
            self.write(tag, text)
        self.assertEqual(validator.validate(self.folder), [])
        self.write("ru", self.english)
        self.assertEqual(validator.validate(self.folder), ["ru: missing key join.devices.few", "ru: missing key join.devices.many"])


if __name__ == "__main__":
    unittest.main()
