#!/usr/bin/env python3
"""Exercise deployment staging with a small production-layout fixture and no network."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


class WebSite(unittest.TestCase):
    def setUp(self):
        repo = Path(__file__).resolve().parents[1]
        scratch = repo / ".local"
        scratch.mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for path in ("scripts/prepare-web.sh", "scripts/prepare-web.py", "web/deploy/_headers",
                     "web/deploy/sw.js", "web/deploy/recovery-sw.js", "web/deploy/worker-update.js"):
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(repo / path, root / path)
        self.script = root / "scripts/prepare-web.sh"
        self.site = root / "build/web"
        self.dist = root / "web/dist"
        (self.dist / "assets").mkdir(parents=True)
        (self.dist / "index.html").write_text(
            '<script type="module" src="/assets/index-abc.js"></script><link rel="stylesheet" href="/assets/index-abc.css">'
            '<link rel="manifest" href="/manifest.webmanifest">'
            '<link rel="apple-touch-icon" href="/icons/apple-touch-180.png">')
        shutil.copy2(repo / "web/public/manifest.webmanifest", self.dist)
        shutil.copytree(repo / "web/public/icons", self.dist / "icons")
        for name in ("index-abc.js", "index-abc.css", "couch_client_core_wasm_bg-abc.wasm",
                     "guest_validator-abc.js", "guest_validator_bg-abc.wasm", "predictor-worker-abc.js",
                     "client--abc.js", "webtransport-abc.js"):
            (self.dist / "assets" / name).write_bytes(b"asset")
        receiver = self.dist / "receiver" / "input"
        receiver.mkdir(parents=True)
        names = dict(glue="rs_gsw_wasm_client.js", wasm="rs_gsw_wasm_bg.wasm",
                     basis_worker="basis-worker.js", basis_wasm="basis_transcoder.wasm")
        for name in names.values():
            (receiver / name).write_bytes(b"asset")
        (receiver / "build.json").write_text(json.dumps(dict(
            schema="render-stream-client-core/1", wasm_bytes=5,
            wasm_sha256=hashlib.sha256(b"asset").hexdigest(), **names)))

        self.version_receiver(receiver)

    def version_receiver(self, directory):
        inventory = json.dumps([
            ["/" + path.name, hashlib.sha256(path.read_bytes()).hexdigest()] for path in sorted(directory.iterdir())
        ], separators=(",", ":"))
        version = hashlib.sha256(inventory.encode()).hexdigest()
        self.receiver = directory.rename(directory.parent / version)
        (self.dist / "assets/index-abc.js").write_text(f'const receiver = "/receiver/{version}/"')

    def stage(self, valid=True, *options):
        result = subprocess.run([self.script, "--from-dist", *options], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)

    def test_headers_and_clean_replacement(self):
        self.stage()
        worker = (self.site / "sw.js").read_bytes()
        (self.site / "sw.js").write_text("old worker")
        (self.site / "old-worker.js").touch()
        self.stage()
        self.assertEqual((self.site / "sw.js").read_bytes(), worker)
        self.assertFalse((self.site / "old-worker.js").exists())
        for path in self.dist.rglob("*"):
            if path.is_file():
                self.assertEqual((self.site / path.relative_to(self.dist)).read_bytes(), path.read_bytes())
        headers = (self.site / "_headers").read_text()
        for value in ("script-src 'self' 'wasm-unsafe-eval';", "worker-src 'self' blob:;",
                      "connect-src 'self' https: wss: http: ws:;", "frame-ancestors 'none';",
                      "Referrer-Policy: no-referrer", "Cache-Control: no-cache", "X-Content-Type-Options: nosniff"):
            self.assertIn(value, headers)

    def test_invalid_input_preserves_previous_site(self):
        self.stage()
        for name in ("fixture.html", "sw.js", "old-worker.js", "_redirects", "assets/index-old.js"):
            with self.subTest(name=name):
                (self.dist / name).write_text("unexpected")
                self.stage(False)
                (self.dist / name).unlink()

    def test_wrong_digest_preserves_previous_site(self):
        self.stage()
        worker = (self.site / "sw.js").read_bytes()
        original = self.receiver.relative_to(self.dist) / "rs_gsw_wasm_bg.wasm"
        (self.dist / original).write_bytes(b"wrong")
        self.version_receiver(self.receiver)
        self.stage(False)
        self.assertEqual((self.site / original).read_bytes(), b"asset")
        self.assertEqual((self.site / "sw.js").read_bytes(), worker)

    def test_receiver_inventory_and_entry_must_agree(self):
        self.stage()
        for file in self.receiver.iterdir():
            with self.subTest(file=file.name):
                contents = file.read_bytes()
                file.write_bytes(contents + b" ")
                self.stage(False)
                file.write_bytes(contents)
        script = self.dist / "assets/index-abc.js"
        script.write_text(script.read_text().replace(self.receiver.name, "0" * 64))
        self.stage(False)
        (self.receiver / "basis-worker.js").write_bytes(b"updated")
        self.version_receiver(self.receiver)
        self.stage()
        self.assertEqual([path.name for path in (self.site / "receiver").iterdir()], [self.receiver.name])

    def test_old_or_extra_receiver_paths(self):
        self.stage()
        (self.dist / "receiver/build.json").write_bytes(b"stray")
        self.stage(False)
        (self.dist / "receiver/build.json").unlink()
        shutil.copytree(self.receiver, self.receiver.parent / ("a" * 64))
        self.stage(False)

    def test_header_only_release(self):
        self.stage()
        worker = self.site / "sw.js"
        original = worker.read_bytes()
        headers = self.dist.parent / "deploy/_headers"
        headers.write_text(headers.read_text() + "  X-Release: updated\n")
        self.stage()
        self.assertNotEqual(worker.read_bytes(), original, "Header changes must update sw.js")

    def test_inventory_digests_and_version(self):
        def check_inventory():
            self.stage()
            worker = (self.site / "sw.js").read_text()
            inventory_json = re.search(r"^const FILES = new Map\((.*)\)$", worker, re.MULTILINE)[1]
            actual = json.loads(inventory_json)
            expected = sorted([
                ["/" if path == self.site / "index.html" else "/" + path.relative_to(self.site).as_posix(),
                 hashlib.sha256(path.read_bytes()).hexdigest()]
                for path in self.site.rglob("*") if path.is_file() and path.name not in ("sw.js", "_headers")
            ])
            self.assertEqual(actual, expected)
            version = hashlib.sha256(inventory_json.encode() + (self.site / "_headers").read_bytes()).hexdigest()
            self.assertIn(f'const VERSION = "{version}"', worker)
            return worker

        original = check_inventory()
        asset = self.dist / "assets/index-abc.css"
        asset.write_bytes(b"new css")
        self.assertNotEqual(check_inventory(), original)
        asset.write_bytes(b"asset")
        self.assertEqual(check_inventory(), original)

    def test_missing_pwa_files(self):
        for name in ("manifest.webmanifest", "icons/icon-192.png", "icons/icon-512.png",
                     "icons/maskable-512.png", "icons/apple-touch-180.png"):
            with self.subTest(name=name):
                path = self.dist / name
                contents = path.read_bytes()
                path.unlink()
                self.stage(False)
                self.assertFalse(self.site.exists())
                path.write_bytes(contents)

    def test_wrong_manifest(self):
        path = self.dist / "manifest.webmanifest"
        manifest = json.loads(path.read_text())
        manifest["start_url"] = "/host"
        path.write_text(json.dumps(manifest))
        self.stage(False)
        self.assertFalse(self.site.exists())

    def test_recovery_option(self):
        self.stage()
        regular = (self.site / "sw.js").read_bytes()
        self.stage(True, "--recovery")
        recovery = (self.site / "sw.js").read_text()
        self.assertIn("self.registration.unregister()", recovery)
        self.assertIn("deleteAppCaches()", recovery)
        self.assertNotIn("addEventListener('fetch'", recovery)
        self.assertEqual({p.name for p in self.site.glob("*.js")}, {"sw.js"})
        self.stage()
        self.assertEqual((self.site / "sw.js").read_bytes(), regular)

    def test_missing_worker(self):
        (self.dist / "assets/predictor-worker-abc.js").unlink()
        self.stage(False)
        self.assertFalse(self.site.exists())

    def test_links(self):
        worker = self.receiver / "basis-worker.js"
        worker.unlink()
        worker.symlink_to(self.script)
        self.stage(False)
        worker.unlink()
        worker.write_bytes(b"asset")
        self.site.parent.mkdir()
        self.site.symlink_to(self.dist)
        self.stage(False)
        self.assertTrue(worker.is_file())


if __name__ == "__main__":
    unittest.main()
