#!/usr/bin/env python3
"""Upload the staged site to Cloudflare Pages, keeping the previous release's files.

A tab opened before an upload still loads the previous release's hashed files, and Pages
serves only what the latest upload holds. The upload therefore also carries each live
/assets/ and /receiver/ file that the new site lacks. Only the live release's inventory is
read, so one previous release is retained.
"""
import argparse
import hashlib
import http.client
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import urllib.request

ORIGIN = "https://godot-couch.pages.dev"
PROJECT = "godot-couch"
BRANCH = "main"
WRANGLER = "wrangler@4.177.0"
CREDENTIALS = ("CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID")
# The live inventory names files to write, so no segment may start with a dot.
RETAINABLE = re.compile(r"/(?:assets|receiver)(?:/[A-Za-z0-9_-][A-Za-z0-9._-]*)+")
NO_RETAIN_HINT = "Use --no-retain to upload without the previous release's files."

_spec = importlib.util.spec_from_file_location("prepare_web", Path(__file__).with_name("prepare-web.py"))
prepare_web = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(prepare_web)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def read_worker(source):
    """The version, inventory text and files that staging wrote into a worker, or None without them."""
    version = re.search(r'^const VERSION = "([0-9a-f]{64})"$', source, re.M)
    inventory = re.search(r"^const FILES = new Map\((.*)\)$", source, re.M)
    if not version or not inventory:
        return None
    entries = json.loads(inventory[1])
    if not isinstance(entries, list) or not all(
            isinstance(entry, list) and len(entry) == 2 and all(isinstance(value, str) for value in entry)
            for entry in entries):
        raise ValueError("Unexpected worker inventory")
    return version[1], inventory[1], dict(entries)


def check_site(site):
    """Require the staged files to be exactly those of the staged worker. Return its version and files."""
    if site.is_symlink() or any(path.is_symlink() for path in site.rglob("*")):
        raise ValueError("build/web must not contain links")
    worker, headers = site / "sw.js", site / "_headers"
    if not worker.is_file() or not headers.is_file():
        raise ValueError("No staged site in build/web; run scripts/prepare-web.sh")
    staged = read_worker(worker.read_text(encoding="utf-8"))
    if staged is None:
        raise ValueError("The worker in build/web has no file inventory (a recovery build?)")
    version, inventory, files = staged
    present = {path.relative_to(site).as_posix() for path in site.rglob("*") if path.is_file()}
    present -= {"sw.js", "_headers"}
    actual = dict(json.loads(prepare_web.inventory_json(site, present)))
    if actual != files:
        differing = sorted(path for path in actual.keys() | files.keys() if actual.get(path) != files.get(path))
        raise ValueError(f"build/web differs from its worker inventory: {differing}")
    if version != sha256(inventory.encode() + headers.read_bytes()):
        raise ValueError("build/web/_headers differs from the staged release")
    return version, files


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def fetch(origin, path):
    request = urllib.request.Request(origin + path, headers={
        "User-Agent": "couch-client-deploy", "Accept-Encoding": "identity", "Cache-Control": "no-cache"})
    try:
        with urllib.request.build_opener(NoRedirect).open(request, timeout=60) as response:
            if response.status != 200:
                raise ValueError(f"Cannot read live {path}: HTTP {response.status}")
            return response.read()
    except (OSError, http.client.HTTPException) as error:
        raise ValueError(f"Cannot read live {path}: {error}") from error


def retain(origin, version, files, tree):
    """Add the live release's files that the new site lacks to the upload tree. Return their paths."""
    try:
        live = read_worker(fetch(origin, "/sw.js").decode("utf-8"))
        if live is None:
            raise ValueError("The live worker has no file inventory (a recovery build?)")
    except ValueError as error:
        raise ValueError(f"{error}. {NO_RETAIN_HINT}") from error
    live_version, _, live_files = live
    # Its own inventory lists nothing to retain, so this upload would drop the files retained before.
    if live_version == version:
        raise ValueError("The live site already runs this release; uploading it again would drop the files "
                         "retained for the release before it. Use --no-retain to upload anyway.")
    kept = []
    for path, digest in sorted(live_files.items()):
        if not path.startswith(("/assets/", "/receiver/")):
            continue
        if path not in files:
            if not RETAINABLE.fullmatch(path):
                raise ValueError(f"Unexpected path in the live inventory: {path!r}")
            kept.append(path)
        elif files[path] != digest:
            raise ValueError(f"{path} has different contents in the live release and the new site")

    def download(path, name):
        data = fetch(origin, path)
        # A status of 200 proves nothing: Pages answers a missing file with the index page.
        if sha256(data) != live_files[path]:
            raise ValueError(f"Live {path} does not match its recorded SHA-256")
        target = tree / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)

    for path in kept:
        download(path, path.removeprefix("/"))
    if kept:
        # Retained files keep the notices they were distributed with.
        notices = "/" + prepare_web.NOTICES
        if notices in live_files:
            download(notices, "licenses-previous.txt")
            kept.append("/licenses-previous.txt")
        else:
            print(f"The live release lists no {notices}; there are no previous notices to retain.")
    return kept


def commit_metadata(root):
    def git(*args):
        return subprocess.check_output(["git", "-C", str(root), *args], text=True).strip()

    return [
        # A 40-character prefix still names the commit in a SHA-256 repository.
        f"--commit-hash={git('rev-parse', 'HEAD')[:40]}",
        f"--commit-message={git('log', '-1', '--format=%s')}",
        f"--commit-dirty={'true' if git('status', '--porcelain') else 'false'}",
    ]


def wrangler_upload(root, tree):
    env = os.environ | {"WRANGLER_SEND_METRICS": "false", "WRANGLER_SEND_ERROR_REPORTS": "false"}
    command = ["mise", "exec", "--", "npx", "--yes", WRANGLER, "pages", "deploy", str(tree),
               f"--project-name={PROJECT}", f"--branch={BRANCH}", *commit_metadata(root)]
    # Wrangler looks for functions and configuration from its working directory, so it
    # runs beside the upload tree. Its errors can quote API URLs holding the account id.
    with subprocess.Popen(command, cwd=tree.parent, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace") as process:
        for line in process.stdout:
            for name in CREDENTIALS:
                line = line.replace(env[name], f"[{name}]")
            print(line, end="", flush=True)
    if process.returncode:
        raise ValueError(f"Wrangler failed with exit status {process.returncode}")


def deploy(root, *, origin=ORIGIN, upload=wrangler_upload, dry_run=False, retain_previous=True):
    build = root / "build"
    site = build / "web"
    if build.is_symlink():
        raise ValueError("Refusing a linked build directory")
    missing = [name for name in CREDENTIALS if not os.environ.get(name)]
    if missing and not dry_run:
        raise ValueError(f"Set {' and '.join(missing)} to upload, or use --dry-run")
    version, files = check_site(site)
    # Retained files go into a copy: build/web stays the release its worker describes.
    with tempfile.TemporaryDirectory(prefix="deploy-", dir=build) as tmp:
        tree = Path(tmp) / "site"
        shutil.copytree(site, tree, symlinks=True)
        # build/web can be restaged meanwhile, so what is uploaded is checked too.
        if check_site(tree) != (version, files):
            raise ValueError("build/web changed while it was being copied; run the upload again")
        kept = retain(origin, version, files, tree) if retain_previous else []
        for path in kept:
            print(f"Retaining {path}")
        print(f"Retained {len(kept)} files of the previous release" if retain_previous
              else "Not retaining the previous release's files")
        if dry_run:
            print("Dry run: nothing uploaded")
        else:
            upload(root, tree)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dry-run", action="store_true", help="do everything except the upload; needs no credentials")
    parser.add_argument("--no-retain", action="store_true", help="upload without reading the live site")
    args = parser.parse_args()
    try:
        deploy(Path(__file__).resolve().parents[1], dry_run=args.dry_run, retain_previous=not args.no_retain)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Cannot deploy web site: {error}") from error


if __name__ == "__main__":
    main()
