#!/usr/bin/env python3
"""Exercise deployment staging and the site notices' checks with small fixtures and no network."""
import hashlib
import importlib.util
from itertools import product
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

REPO = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location("third_party_licenses", REPO / "scripts/third-party-licenses.py")
notices = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(notices)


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
            '<link rel="apple-touch-icon" href="/icons/apple-touch-180.png">'
            '<link rel="license" href="/licenses.txt">')
        (self.dist / "licenses.txt").write_text("licence texts")
        shutil.copy2(repo / "web/public/manifest.webmanifest", self.dist)
        shutil.copytree(repo / "web/public/icons", self.dist / "icons")
        for name in ("index-abc.js", "index-abc.css", "couch_client_core_wasm_bg-abc.wasm",
                     "guest_validator-abc.js", "guest_validator_bg-abc.wasm", "predictor-worker-abc.js",
                     "client--abc.js", "webtransport-abc.js", "scan-worker-abc.js", "qr_decoder_bg-abc.wasm",
                     "audio-abc.js", "transport.worker-abc.js", "mixer.worklet-abc.js"):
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
                      "Referrer-Policy: no-referrer", "Permissions-Policy: camera=(self)", "Cache-Control: no-cache", "X-Content-Type-Options: nosniff"):
            self.assertIn(value, headers)

    def test_invalid_input_preserves_previous_site(self):
        self.stage()
        for name in ("fixture.html", "sw.js", "old-worker.js", "_redirects", "assets/index-old.js"):
            with self.subTest(name=name):
                (self.dist / name).write_text("unexpected")
                self.stage(False)
                (self.dist / name).unlink()

    def test_scanner_and_sound_files_are_part_of_the_installed_site(self):
        self.stage()
        worker = (self.site / "sw.js").read_text()
        for name in ("scan-worker-abc.js", "qr_decoder_bg-abc.wasm",
                     "audio-abc.js", "transport.worker-abc.js", "mixer.worklet-abc.js"):
            with self.subTest(name=name):
                self.assertIn(f'"/assets/{name}"', worker)
                contents = (self.dist / "assets" / name).read_bytes()
                (self.dist / "assets" / name).unlink()
                self.stage(False)
                (self.dist / "assets" / name).write_bytes(contents)

    def test_catalogue_scripts_are_in_the_offline_inventory(self):
        language = self.dist / "assets/texts-de-abc.js"
        language.write_text('export default {"hosts.title":"Hosts"}')
        self.stage()
        self.assertIn('"/assets/texts-de-abc.js"', (self.site / "sw.js").read_text())
        for name in ("texts-de-old.js", "texts-de-abc.json", "texts-xx-abc.js"):
            extra = language.with_name(name)
            with self.subTest(name=name):
                extra.write_text("extra")
                self.stage(False)
                extra.unlink()

    def test_preload_helper_matches_entry(self):
        helper = self.dist / "assets/preload-helper-abc.js"
        entry = self.dist / "index.html"
        link = '<link rel="modulepreload" href="/assets/preload-helper-abc.js">'
        for hosted in (False, True):
            with self.subTest(hosted=hosted):
                if hosted:
                    script = self.make_hosted()
                    script.write_text(script.read_text() + '; const buildUrl = receiver + "build.txt"')
                check = self.check_hosted if hosted else self.stage
                original = entry.read_text()
                helper.write_text("export {}")
                check(False)
                entry.write_text(original + link)
                check(True)
                duplicate = helper.with_name("preload-helper-other.js")
                duplicate.write_text("export {}")
                check(False)
                duplicate.unlink()
                helper.unlink()
                check(False)
                entry.write_text(original)

    def test_hosted_language_script_and_offline_page(self):
        script = self.make_hosted()
        script.write_text(script.read_text() + '; const buildUrl = receiver + "build.txt"')
        (self.dist / "assets/texts-de-abc.js").write_text('export default {}')
        self.check_hosted(False)
        (self.dist / "offline-de.html").write_text('<html lang="de">')
        self.check_hosted(True)
        (self.dist / "assets/texts-fr-abc.json").write_text('{}')
        self.check_hosted(False)

    def check_hosted(self, valid, *options):
        result = subprocess.run(["python3", self.script.with_suffix(".py"), "--check-hosted", self.dist, *options],
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)

    def make_hosted(self):
        (self.receiver / "build.json").rename(self.receiver / "build.txt")
        self.version_receiver(self.receiver)
        assets = self.dist / "assets"
        for name in ("scan-worker-abc.js", "qr_decoder_bg-abc.wasm"):
            (assets / name).unlink()
        script = (assets / "index-abc.js").rename(assets / "hosted-abc.js")
        (assets / "index-abc.css").rename(assets / "hosted-abc.css")
        index = self.dist / "index.html"
        index.write_text(index.read_text().replace("index-abc", "hosted-abc").replace("apple-touch", "icon")
                         + '<input id="player">')
        manifest = self.dist / "manifest.webmanifest"
        app = json.loads(manifest.read_text())
        app["icons"] = [icon for icon in app["icons"] if icon["purpose"] == "any"]
        manifest.write_text(json.dumps(app))
        (self.dist / "icons/apple-touch-180.png").rename(self.dist / "icons/icon-180.png")
        (self.dist / "icons/maskable-512.png").unlink()
        for name in ("headers.txt", "sw.js", "offline.html"):
            (self.dist / name).write_text("asset")
        return script

    def test_hosted_output_has_its_own_entry_and_receiver_without_the_scanner(self):
        self.check_hosted(False)
        script = self.make_hosted()
        self.check_hosted(False)  # The module doesn't ask for the renamed manifest yet.
        script.write_text(script.read_text() + '; const buildUrl = receiver + "build.txt"')
        self.check_hosted(True)
        for path in ("build.json", "assets/scan-worker-abc.js", "assets/qr_decoder_bg-abc.wasm"):
            with self.subTest(path=path):
                (self.dist / path).write_bytes(b"extra")
                self.check_hosted(False)
                (self.dist / path).unlink()
        index = self.dist / "index.html"
        index.write_text(index.read_text() + '<input id="address">')
        self.check_hosted(False)

    def test_replacing_hosted_build_before_sound(self):
        script = self.make_hosted()
        script.write_text(script.read_text() + '; const buildUrl = receiver + "build.txt"')
        assets = self.dist / "assets"
        sound = ("audio-abc.js", "transport.worker-abc.js", "mixer.worklet-abc.js")
        for present in product((False, True), repeat=len(sound)):
            for name, included in zip(sound, present):
                if included:
                    (assets / name).write_bytes(b"asset")
                else:
                    (assets / name).unlink(missing_ok=True)
            with self.subTest(present=present, replacing=False):
                self.check_hosted(all(present))
            with self.subTest(present=present, replacing=True):
                self.check_hosted(all(present) or not any(present), "--replacing")
        for name in sound:
            (assets / name).unlink()
        (assets / "unknown.js").write_bytes(b"extra")
        self.check_hosted(False, "--replacing")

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

    def test_missing_or_empty_notices(self):
        path = self.dist / "licenses.txt"
        for contents in (None, b""):
            with self.subTest(contents=contents):
                path.unlink() if contents is None else path.write_bytes(contents)
                self.stage(False)
                self.assertFalse(self.site.exists())
                path.write_text("licence texts")

    def test_unreferenced_notices(self):
        entry = self.dist / "index.html"
        page = entry.read_text()
        link = '<link rel="license" href="/licenses.txt">'
        for replacement in ("", f"<!-- {link} -->", '<link rel="prefetch" href="/licenses.txt">',
                            '<a href="/licenses.txt">Licences</a>', '<link rel="license" href="/other.txt">'):
            with self.subTest(replacement=replacement):
                entry.write_text(page.replace(link, replacement))
                self.stage(False)
                self.assertFalse(self.site.exists())
        entry.write_text(page.replace(link, '<link href="/licenses.txt" rel="License" />'))
        self.stage()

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


class Notices(unittest.TestCase):
    ALLOCATOR = ("/*\n This is a version (aka dlmalloc) of malloc/free/realloc written by\n"
                 " Doug Lea and released to the public domain, as explained at\n"
                 " http://creativecommons.org/publicdomain/zero/1.0/\n \n * Version 2.8.6\n*/\n")

    def test_transcoder_allocator_declaration(self):
        scratch = REPO / ".local"
        scratch.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            scenewire, emsdk = Path(tmp) / "scenewire", Path(tmp) / "emsdk"
            emscripten = emsdk / "upstream/emscripten"

            def write(path, text="licence\n"):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)

            write(scenewire / "render-stream/scripts/build-basis-transcoder.sh", 'EXPECTED_EMCC="4.0.11"\n')
            write(scenewire / "render-stream/third_party/basis_universal/transcoder/basisu_transcoder.h",
                  "// Copyright (C) Example\n")
            write(scenewire / "render-stream/third_party/basis_universal/LICENSE")
            write(scenewire / "render-stream/capture/vendor/zstd/LICENSE")
            write(emscripten / "emscripten-version.txt", '"4.0.11"\n')
            write(emscripten / "LICENSE")
            for name in ("libc/musl/COPYRIGHT", "libcxx/LICENSE.TXT", "libcxxabi/LICENSE.TXT",
                         "compiler-rt/LICENSE.TXT", "llvm-libc/LICENSE.TXT"):
                write(emscripten / "system/lib" / name)
            allocator = emscripten / "system/lib/dlmalloc.c"
            with mock.patch.dict(os.environ, {"EMSDK_DIR": str(emsdk)}):
                write(allocator, self.ALLOCATOR)
                text = "".join(notices.transcoder_sections(scenewire))
                self.assertIn("Doug Lea and released to the public domain", text)
                self.assertNotIn("Version 2.8.6", text)
                for source in ("/* another allocator */\n", self.ALLOCATOR.replace("public domain,", "somewhere,")):
                    with self.subTest(source=source):
                        write(allocator, source)
                        with self.assertRaisesRegex(ValueError, "public domain declaration"):
                            notices.transcoder_sections(scenewire)
                allocator.unlink()
                with self.assertRaises(OSError):
                    notices.transcoder_sections(scenewire)

    @unittest.skipUnless(shutil.which("cargo") and (REPO / "scripts/lib/paths.sh").is_file(), "cargo is not installed")
    def test_qr_decoder_crates_have_notices(self):
        try:
            scenewire = notices.scenewire_root()
        except subprocess.CalledProcessError:
            self.skipTest("no Scenewire checkout")
        listed = {(pkg["name"], pkg["version"]) for pkg in notices.web_crates(scenewire)}
        linked = [pkg for pkg in notices.wasm_packages(REPO / "core/qr/wasm/Cargo.toml", ()) if pkg["source"]]
        # The decoder, its character sets and the browser clock that a decode reads.
        self.assertLessEqual({"rxing", "encoding_rs", "chrono", "js-sys"}, {pkg["name"] for pkg in linked})
        for pkg in linked:
            with self.subTest(crate=pkg["name"]):
                self.assertIn((pkg["name"], pkg["version"]), listed)
                self.assertIn(f"Rust crate {pkg['name']} {pkg['version']} (", notices.crate_section(pkg))

    def test_vite_own_licence(self):
        own = "# Vite core license\nVite is released under the MIT license."
        bundled = f"{notices.VITE_BUNDLED}\nMIT License of a build tool"
        self.assertEqual(notices.vite_own_licence(f"{own}\n\n{bundled}"), own)
        for text in (bundled, f" \n\n{bundled}"):
            with self.subTest(text=text), self.assertRaisesRegex(ValueError, "no licence of its own"):
                notices.vite_own_licence(text)

    @unittest.skipUnless((REPO / "web/node_modules/vite/LICENSE.md").is_file(), "web packages are not installed")
    def test_installed_vite_licence(self):
        text = (REPO / "web/node_modules/vite/LICENSE.md").read_text(encoding="utf-8")
        self.assertIn("MIT", notices.vite_own_licence(text))


if __name__ == "__main__":
    unittest.main()
