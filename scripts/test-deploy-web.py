#!/usr/bin/env python3
"""Exercise the Pages upload against a local server and stub uploaders, with no network."""
import contextlib
import hashlib
import http.server
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import unittest
from unittest import mock

REPO = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location("deploy_web", REPO / "scripts/deploy-web.py")
deploy_web = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(deploy_web)

OLD = {
    "index.html": b"<p>old</p>",
    "licenses.txt": b"notices: vue, dropped-dependency",
    "icons/icon.png": b"old icon",
    "assets/index-old.js": b"old entry",
    "assets/shared-abc.css": b"shared",
    "receiver/aaaa/client.js": b"old receiver",
}
NEW = {
    "index.html": b"<p>new</p>",
    "licenses.txt": b"notices: vue",
    "icons/icon.png": b"new icon",
    "assets/index-new.js": b"new entry",
    "assets/shared-abc.css": b"shared",
    "receiver/bbbb/client.js": b"new receiver",
}
RETAINED = {name: OLD[name] for name in ("assets/index-old.js", "receiver/aaaa/client.js")}
TOKEN, ACCOUNT = "token-value-for-test", "account-value-for-test"


def stage(site, files, recovery=False):
    for name, data in files.items():
        (site / name).parent.mkdir(parents=True, exist_ok=True)
        (site / name).write_bytes(data)
    shutil.copyfile(REPO / "web/deploy/_headers", site / "_headers")
    deploy_web.prepare_web.write_worker(site, REPO / "web/deploy", set(files), recovery)


def snapshot(directory):
    return {path.relative_to(directory).as_posix(): path.read_bytes()
            for path in directory.rglob("*") if path.is_file()}


class Pages(http.server.BaseHTTPRequestHandler):
    """Like Pages: an unknown path gets the index page, and /index.html redirects to /."""

    def do_GET(self):
        self.server.requests.append(self.path)
        if self.path == "/index.html":
            self.send_response(308)
            self.send_header("Location", "/")
            self.end_headers()
            return
        body = self.server.files.get(self.path, self.server.files["/"])
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Deploy(unittest.TestCase):
    def setUp(self):
        scratch = REPO / ".local"
        scratch.mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.site = self.root / "build/web"
        stage(self.site, NEW)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
        self.server.requests = []
        self.origin = f"http://127.0.0.1:{self.server.server_port}"
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        environment = mock.patch.dict(os.environ, {
            "CLOUDFLARE_API_TOKEN": TOKEN, "CLOUDFLARE_ACCOUNT_ID": ACCOUNT, "no_proxy": "*"})
        environment.start()
        self.addCleanup(environment.stop)
        self.publish(OLD)
        self.uploads = []

    def publish(self, files, recovery=False):
        """Make the local server serve a release staged from these files."""
        shutil.rmtree(self.root / "live", ignore_errors=True)
        stage(self.root / "live", files, recovery)
        self.server.files = {"/" if name == "index.html" else "/" + name: data
                             for name, data in snapshot(self.root / "live").items() if name != "_headers"}

    def upload(self, root, tree):
        self.assertEqual(root, self.root)
        self.uploads.append(snapshot(tree))

    def run_deploy(self, error=None, **options):
        before = snapshot(self.site)
        output = io.StringIO()
        options = {"origin": self.origin, "upload": self.upload} | options
        with contextlib.redirect_stdout(output):
            if error:
                with self.assertRaisesRegex(ValueError, error):
                    deploy_web.deploy(self.root, **options)
                self.assertEqual(self.uploads, [])
            else:
                deploy_web.deploy(self.root, **options)
        self.assertEqual(snapshot(self.site), before, "build/web must not change")
        self.assertEqual([path.name for path in self.site.parent.iterdir()], ["web"], "Temporary tree left behind")
        return output.getvalue()

    def uploaded(self):
        self.assertEqual(len(self.uploads), 1)
        return self.uploads.pop()

    def test_retains_previous_files_beside_a_changed_index(self):
        output = self.run_deploy()
        self.assertEqual(self.uploaded(),
                         snapshot(self.site) | RETAINED | {"licenses-previous.txt": OLD["licenses.txt"]})
        for name in RETAINED:
            self.assertIn(f"Retaining /{name}\n", output)
        self.assertEqual(sorted(self.server.requests),
                         sorted(["/sw.js", "/licenses.txt", *("/" + name for name in RETAINED)]))

    def test_dropped_dependency_keeps_its_notices(self):
        self.run_deploy()
        tree = self.uploaded()
        self.assertNotIn(b"dropped-dependency", tree["licenses.txt"])
        self.assertIn(b"dropped-dependency", tree["licenses-previous.txt"])

    def test_live_release_without_notices(self):
        self.publish({name: data for name, data in OLD.items() if name != "licenses.txt"})
        output = self.run_deploy()
        self.assertEqual(self.uploaded(), snapshot(self.site) | RETAINED)
        self.assertEqual(output.count("lists no /licenses.txt"), 1)

    def test_nothing_to_retain(self):
        self.publish(NEW | {"index.html": OLD["index.html"]})
        self.run_deploy()
        self.assertEqual(self.uploaded(), snapshot(self.site))
        self.assertEqual(self.server.requests, ["/sw.js"])

    def test_release_already_live(self):
        self.publish(NEW)
        for dry_run in (True, False):
            with self.subTest(dry_run=dry_run):
                self.run_deploy("already runs this release.*--no-retain", dry_run=dry_run)
        self.assertEqual(self.server.requests, ["/sw.js", "/sw.js"])
        self.run_deploy(retain_previous=False)
        self.assertEqual(self.uploaded(), snapshot(self.site))

    def test_site_changed_during_the_copy(self):
        check_site = deploy_web.check_site
        # The replacement drops a stylesheet that the live release shares with the validated site.
        replaced = {name: data for name, data in NEW.items() if name != "assets/shared-abc.css"}
        replaced["assets/other-def.css"] = b"other"

        def restage():
            shutil.rmtree(self.site)
            stage(self.site, replaced)

        def link():
            icon = self.site / "icons/icon.png"
            icon.rename(self.root / "icon.png")
            icon.symlink_to(self.root / "icon.png")

        for change, error in ((restage, "build/web changed while it was being copied"),
                              (link, "must not contain links")):
            with self.subTest(change=change.__name__):
                shutil.rmtree(self.site)
                stage(self.site, NEW)

                def check_then_change(site):
                    result = check_site(site)
                    if site == self.site:
                        change()
                    return result

                with mock.patch.object(deploy_web, "check_site", check_then_change), \
                        self.assertRaisesRegex(ValueError, error):
                    deploy_web.deploy(self.root, origin=self.origin, upload=self.upload)
                self.assertEqual(self.uploads, [])
                self.assertEqual(self.server.requests, [])

    def test_wrong_digest(self):
        for path in ("/receiver/aaaa/client.js", "/licenses.txt"):
            with self.subTest(path=path):
                self.publish(OLD)
                self.server.files[path] = b"tampered"
                self.run_deploy(f"Live {path} does not match its recorded SHA-256")

    def test_missing_file_answered_with_the_index_page(self):
        del self.server.files["/assets/index-old.js"]
        self.run_deploy("Live /assets/index-old.js does not match")

    def test_redirected_file(self):
        with mock.patch.object(Pages, "do_GET", lambda handler: (
                handler.send_response(308), handler.send_header("Location", "/"), handler.end_headers())):
            self.run_deploy("Cannot read live /sw.js: HTTP Error 308.*--no-retain")

    def test_content_conflict(self):
        for name in ("assets/shared-abc.css", "receiver/bbbb/client.js"):
            with self.subTest(name=name):
                self.publish(OLD | {name: b"different"})
                self.server.requests.clear()
                self.run_deploy(f"/{name} has different contents")
                self.assertEqual(self.server.requests, ["/sw.js"])

    def test_unsafe_live_path(self):
        worker = self.server.files["/sw.js"]
        for path in (b"/assets/../../escaped", b"/assets/.hidden", b"/assets//root", b"/assets/a%2fb"):
            with self.subTest(path=path):
                self.server.files["/sw.js"] = worker.replace(b"/assets/index-old.js", path)
                self.run_deploy("Unexpected path in the live inventory")

    def test_recovery_worker_and_no_retain(self):
        self.publish(OLD, recovery=True)
        self.run_deploy("no file inventory.*--no-retain")
        self.server.requests.clear()
        self.run_deploy(retain_previous=False)
        self.assertEqual(self.uploaded(), snapshot(self.site))
        self.assertEqual(self.server.requests, [])

    def test_site_without_a_worker(self):
        del self.server.files["/sw.js"]
        self.run_deploy("no file inventory")

    def test_unreachable_site(self):
        self.server.shutdown()
        self.server.server_close()
        self.run_deploy("Cannot read live /sw.js.*--no-retain")
        self.run_deploy(retain_previous=False)
        self.assertEqual(self.uploaded(), snapshot(self.site))

    def test_dry_run_needs_no_credentials(self):
        del os.environ["CLOUDFLARE_API_TOKEN"], os.environ["CLOUDFLARE_ACCOUNT_ID"]
        output = self.run_deploy(dry_run=True)
        self.assertEqual(self.uploads, [])
        for name in (*RETAINED, "licenses-previous.txt"):
            self.assertIn(f"Retaining /{name}\n", output)
        self.assertIn("Dry run: nothing uploaded", output)

    def test_upload_needs_credentials(self):
        for name in deploy_web.CREDENTIALS:
            with self.subTest(name=name), mock.patch.dict(os.environ, {name: ""}):
                self.run_deploy(f"Set {name} to upload")
        self.assertEqual(self.server.requests, [])

    def test_site_must_match_its_worker(self):
        def check(error):
            self.run_deploy(error, dry_run=True)
            shutil.rmtree(self.site)
            stage(self.site, NEW)

        (self.site / "stray.js").write_bytes(b"stray")
        check("differs from its worker inventory.*/stray.js")
        (self.site / "assets/index-new.js").write_bytes(b"edited")
        check("differs from its worker inventory.*/assets/index-new.js")
        (self.site / "licenses.txt").unlink()
        check("differs from its worker inventory.*/licenses.txt")
        (self.site / "_headers").write_text("changed")
        check("_headers differs")
        stage(self.site, NEW, recovery=True)
        check("no file inventory")
        (self.site / "linked").symlink_to(self.site / "index.html")
        check("must not contain links")
        (self.site / "sw.js").unlink()
        self.run_deploy("No staged site", dry_run=True)
        self.assertEqual(self.server.requests, [])

    def stub_mise(self, status):
        """Replace mise, and so Wrangler, with a script recording what it was asked to run."""
        commands = self.root / "commands"
        commands.mkdir(exist_ok=True)
        stub = commands / "mise"
        stub.write_text(
            "#!/usr/bin/env bash\n"
            f'printf "%s\\n" "$@" > "{self.root}/arguments"\n'
            f'pwd > "{self.root}/directory"\n'
            'echo "metrics=$WRANGLER_SEND_METRICS"\n'
            'echo "failed: /accounts/$CLOUDFLARE_ACCOUNT_ID with $CLOUDFLARE_API_TOKEN" >&2\n'
            f"exit {status}\n")
        stub.chmod(0o755)
        os.environ["PATH"] = f"{commands}{os.pathsep}{os.environ['PATH']}"

    def test_wrangler_command(self):
        def git(*args):
            return subprocess.check_output(
                ["git", "-C", str(self.root), "-c", "user.name=test", "-c", "user.email=test@invalid",
                 "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", *args], text=True).strip()

        git("init", "-q", "--object-format=sha256")
        (self.root / ".gitignore").write_text("*\n")
        git("add", "-f", ".gitignore")
        git("commit", "-qm", "-- release subject")
        self.stub_mise(0)
        output = self.run_deploy(upload=deploy_web.wrangler_upload)
        arguments = (self.root / "arguments").read_text().splitlines()
        tree = Path(arguments[7])
        self.assertEqual(arguments[:7], ["exec", "--", "npx", "--yes", "wrangler@4.177.0", "pages", "deploy"])
        self.assertEqual(arguments[8:], [
            "--project-name=godot-couch", "--branch=main", f"--commit-hash={git('rev-parse', 'HEAD')[:40]}",
            "--commit-message=-- release subject", "--commit-dirty=false"])
        self.assertEqual(Path((self.root / "directory").read_text().strip()), tree.parent)
        self.assertEqual(tree.parent.parent, self.site.parent)
        self.assertIn("metrics=false", output)
        self.assertIn("/accounts/[CLOUDFLARE_ACCOUNT_ID] with [CLOUDFLARE_API_TOKEN]", output)
        self.assertNotIn(TOKEN, output)
        self.assertNotIn(ACCOUNT, output)
        self.stub_mise(3)
        self.run_deploy("Wrangler failed with exit status 3", upload=deploy_web.wrangler_upload)

    def test_shell_entry_point(self):
        for name in ("deploy-web.sh", "deploy-web.py", "prepare-web.py"):
            (self.root / "scripts").mkdir(exist_ok=True)
            shutil.copy2(REPO / "scripts" / name, self.root / "scripts" / name)
        environment = {name: value for name, value in os.environ.items() if name not in deploy_web.CREDENTIALS}

        def run(*options):
            return subprocess.run([self.root / "scripts/deploy-web.sh", *options], env=environment,
                                  capture_output=True, text=True, timeout=30)

        result = run("--dry-run", "--no-retain")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Dry run: nothing uploaded", result.stdout)
        result = run("--no-retain")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Cannot deploy web site: Set CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID", result.stderr)
        self.assertEqual(run("--unknown").returncode, 2)


if __name__ == "__main__":
    unittest.main()
