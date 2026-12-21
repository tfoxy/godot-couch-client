#!/usr/bin/env python3
"""Exercise deployment staging with a small production-layout fixture and no network."""
import hashlib
import json
from pathlib import Path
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
        for path in ("scripts/prepare-web.sh", "scripts/prepare-web.py", "web/deploy/_headers"):
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(repo / path, root / path)
        self.script = root / "scripts/prepare-web.sh"
        self.site = root / "build/web"
        self.dist = root / "web/dist"
        (self.dist / "assets").mkdir(parents=True)
        (self.dist / "index.html").write_text(
            '<script type="module" src="/assets/index-abc.js"></script><link rel="stylesheet" href="/assets/index-abc.css">')
        for name in ("index-abc.js", "index-abc.css", "couch_client_core_wasm_bg-abc.wasm",
                     "guest_validator-abc.js", "guest_validator_bg-abc.wasm", "predictor-worker-abc.js",
                     "client--abc.js", "webtransport-abc.js"):
            (self.dist / "assets" / name).write_bytes(b"asset")
        receiver = self.dist / "receiver"
        receiver.mkdir()
        names = dict(glue="rs_gsw_wasm_client.js", wasm="rs_gsw_wasm_bg.wasm",
                     basis_worker="basis-worker.js", basis_wasm="basis_transcoder.wasm")
        for name in names.values():
            (receiver / name).write_bytes(b"asset")
        (receiver / "build.json").write_text(json.dumps(dict(
            schema="render-stream-client-core/1", wasm_bytes=5,
            wasm_sha256=hashlib.sha256(b"asset").hexdigest(), **names)))

    def stage(self, valid=True):
        result = subprocess.run([self.script, "--from-dist"], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)

    def test_headers_and_clean_replacement(self):
        self.stage()
        (self.site / "sw.js").touch()
        self.stage()
        self.assertFalse((self.site / "sw.js").exists())
        for path in self.dist.rglob("*"):
            if path.is_file():
                self.assertEqual((self.site / path.relative_to(self.dist)).read_bytes(), path.read_bytes())
        headers = (self.site / "_headers").read_text()
        for value in ("script-src 'self' 'wasm-unsafe-eval';", "worker-src 'self' blob:;",
                      "connect-src 'self' https: wss:;", "frame-ancestors 'none';",
                      "Referrer-Policy: no-referrer", "Cache-Control: no-cache", "X-Content-Type-Options: nosniff"):
            self.assertIn(value, headers)

    def test_invalid_input_preserves_previous_site(self):
        self.stage()
        for name in ("fixture.html", "sw.js", "_redirects", "assets/index-old.js"):
            with self.subTest(name=name):
                (self.dist / name).write_text("unexpected")
                self.stage(False)
                (self.dist / name).unlink()
        (self.dist / "receiver/rs_gsw_wasm_bg.wasm").write_bytes(b"wrong")
        self.stage(False)
        self.assertEqual((self.site / "receiver/rs_gsw_wasm_bg.wasm").read_bytes(), b"asset")

    def test_missing_worker(self):
        (self.dist / "assets/predictor-worker-abc.js").unlink()
        self.stage(False)
        self.assertFalse(self.site.exists())

    def test_links(self):
        worker = self.dist / "receiver/basis-worker.js"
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
