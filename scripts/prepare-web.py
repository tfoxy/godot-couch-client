"""Stage the production Vite entry and its installed receiver at the root of a dedicated site."""
import argparse
import hashlib
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import shutil
import tempfile


# Keep host applications, extra workers, development fixtures and source maps out
# of the site. The root worker is generated from this exact inventory at staging.
SHARED_ASSETS = (
    "couch_client_core_wasm_bg.wasm",
    "guest_validator.js", "guest_validator_bg.wasm", "predictor-worker.js",
    "client.js", "webtransport.js",
)
# The entry bundles English. Other catalogues are optional script chunks, one
# per supported language; the hosted offline pages are self-contained HTML.
TEXT_LANGUAGES = ("zh-Hans", "de", "es-419", "es-ES", "fr", "it", "ja", "ko", "pl", "pt-BR", "ru", "th", "tr")
SOUND_ASSETS = ("audio.js", "transport.worker.js", "mixer.worklet.js")
ASSETS = ("index.js", "index.css", "scan-worker.js", "qr_decoder_bg.wasm", *SHARED_ASSETS)
HOSTED_ASSETS = ("hosted.js", "hosted.css", *SHARED_ASSETS)
RECEIVER = {
    "glue": "rs_gsw_wasm_client.js", "wasm": "rs_gsw_wasm_bg.wasm",
    "basis_worker": "basis-worker.js", "basis_wasm": "basis_transcoder.wasm",
}
ICONS = (
    ("icons/icon-192.png", "192x192", "any"),
    ("icons/icon-512.png", "512x512", "any"),
    ("icons/maskable-512.png", "512x512", "maskable"),
)
# The licence texts of everything the site distributes (scripts/third-party-licenses.py --web).
NOTICES = "licenses.txt"


class LicenceLinks(HTMLParser):
    """The targets of a page's rel="license" link elements."""

    def __init__(self):
        super().__init__()
        self.targets = set()

    def handle_starttag(self, tag, attrs):
        # As in a browser, the first of repeated attributes wins.
        values = dict(reversed(attrs))
        if tag == "link" and "license" in (values.get("rel") or "").lower().split():
            self.targets.add(values.get("href"))


def inventory_json(directory, files):
    # Pages redirects /index.html to /. Verify the page at its canonical URL.
    return json.dumps(sorted(
        ["/" if path == "index.html" else "/" + path, hashlib.sha256((directory / path).read_bytes()).hexdigest()]
        for path in files
    ), separators=(",", ":"))


def asset_paths(files, asset):
    name, ext = asset.rsplit(".", 1)
    pattern = rf"assets/{re.escape(name)}-[A-Za-z0-9_-]+\.{ext}"
    return [path for path in files if re.fullmatch(pattern, path)]


def check_dist(dist, hosted=False, replacing=False):
    if dist.is_symlink() or any(p.is_symlink() for p in dist.rglob("*")):
        raise ValueError("web/dist must not contain links")
    files = {p.relative_to(dist).as_posix() for p in dist.rglob("*") if p.is_file()}
    build = "build.txt" if hosted else "build.json"
    pattern = r"receiver/([0-9a-f]{64})/" + re.escape(build)
    versions = [match[1] for path in files if (match := re.fullmatch(pattern, path))]
    if len(versions) != 1:
        raise ValueError("Expected one versioned receiver")
    receiver = "receiver/" + versions[0]
    names = {build, *RECEIVER.values()}
    icons = [icon for icon in ICONS if not hosted or icon[2] == "any"]
    apple = "icons/icon-180.png" if hosted else "icons/apple-touch-180.png"
    expected = {"index.html", NOTICES, *(receiver + "/" + name for name in names),
                "manifest.webmanifest", apple, *(path for path, _, _ in icons)}
    html = (dist / "index.html").read_text(encoding="utf-8")
    if hosted:
        expected.update(("sw.js", "offline.html", "headers.txt"))
        if re.search(r'id="(address|automatic|scan|scanner|saved-hosts)"', html) or 'id="player"' not in html:
            raise ValueError("Expected only player selection in the hosted entry")
    entry = "hosted" if hosted else "index"
    assets = HOSTED_ASSETS if hosted else ASSETS
    if not (hosted and replacing) or any(asset_paths(files, asset) for asset in SOUND_ASSETS):
        assets += SOUND_ASSETS
    for asset in assets:
        name, ext = asset.rsplit(".", 1)
        matches = asset_paths(files, asset)
        if len(matches) != 1:
            raise ValueError(f"Expected one production asset for {asset}")
        path = matches[0]
        if name == entry and f'"/{path}"' not in html:
            raise ValueError(f"Entry does not reference {path}")
        if asset == entry + ".js":
            script = (dist / path).read_text(encoding="utf-8")
            if f"/{receiver}/" not in script or (hosted and build not in script):
                raise ValueError("Entry module does not reference the staged receiver")
            if hosted and any(text in script for text in ("getUserMedia", "couch-client.saved-hosts")):
                raise ValueError("Address or scanner controls in the hosted script")
        if hosted and ext == "css" and re.search(r"\.scanner|#scan\b|#address\b|#saved-hosts", (dist / path).read_text()):
            raise ValueError("Address or scanner styles in the hosted page")
        expected.add(path)
    # Vite can split the dynamic-import preload helper out of the entry. Older
    # builds keep it inline; when split, the entry preloads the hashed script.
    helpers = asset_paths(files, "preload-helper.js")
    referenced_helpers = set(re.findall(r'"/(assets/preload-helper-[A-Za-z0-9_-]+\.js)"', html))
    if len(helpers) > 1 or set(helpers) != referenced_helpers:
        raise ValueError("Expected the preload helper referenced by the entry")
    expected.update(helpers)
    for language in TEXT_LANGUAGES:
        chunks = asset_paths(files, f"texts-{language}.js")
        if len(chunks) > 1:
            raise ValueError(f"Multiple catalogue scripts for {language}")
        expected.update(chunks)
        if hosted and chunks:
            expected.add(f"offline-{language}.html")
    if files != expected:
        raise ValueError(f"Unexpected or missing site files: {sorted(files ^ expected)}")
    for path in files:
        if not (dist / path).stat().st_size:
            raise ValueError(f"Empty site file: {path}")
    for path in ("manifest.webmanifest", apple):
        if f'"/{path}"' not in html:
            raise ValueError(f"Entry does not reference {path}")
    links = LicenceLinks()
    links.feed(html)
    links.close()
    if "/" + NOTICES not in links.targets:
        raise ValueError(f"Entry has no license link to {NOTICES}")
    app = json.loads((dist / "manifest.webmanifest").read_text(encoding="utf-8"))
    if (not isinstance(app, dict) or any(app.get(key) != value for key, value in
            (("id", "/"), ("start_url", "/"), ("scope", "/"), ("display", "standalone")))
            or app.get("icons") != [dict(src="/" + path, sizes=size, type="image/png", purpose=purpose)
                                   for path, size, purpose in icons]):
        raise ValueError("Unexpected app manifest")
    inventory = inventory_json(dist / receiver, names)
    if hashlib.sha256(inventory.encode()).hexdigest() != versions[0]:
        raise ValueError("Receiver files do not match their version")
    manifest = json.loads((dist / receiver / build).read_text(encoding="utf-8"))
    if (not isinstance(manifest, dict) or manifest.get("schema") != "render-stream-client-core/1"
            or not RECEIVER.items() <= manifest.items()):
        raise ValueError("Unexpected receiver asset paths")
    wasm = (dist / receiver / RECEIVER["wasm"]).read_bytes()
    if manifest.get("wasm_bytes") != len(wasm) or manifest.get("wasm_sha256") != hashlib.sha256(wasm).hexdigest():
        raise ValueError("Receiver Wasm does not match its build manifest")
    return files


def write_worker(site, deploy, files, recovery):
    common = (deploy / "worker-update.js").read_text(encoding="utf-8")
    if recovery:
        source = common + "\n" + (deploy / "recovery-sw.js").read_text(encoding="utf-8")
    else:
        inventory = inventory_json(site, files)
        # Cached responses include the site's headers, even when the bytes are unchanged.
        version = hashlib.sha256(inventory.encode() + (site / "_headers").read_bytes()).hexdigest()
        source = (f'const VERSION = "{version}"\nconst FILES = new Map({inventory})\n\n'
                  + common + "\n" + (deploy / "sw.js").read_text(encoding="utf-8"))
    (site / "sw.js").write_text(source, encoding="utf-8")


def prepare(root, recovery=False):
    dist = root / "web/dist"
    deploy = root / "web/deploy"
    headers = deploy / "_headers"
    build = root / "build"
    output = build / "web"
    worker_sources = (deploy / "worker-update.js", deploy / "sw.js", deploy / "recovery-sw.js")
    if any(p.is_symlink() for p in (root / "web", deploy, headers, *worker_sources, build, output)):
        raise ValueError("Refusing linked deployment paths")
    files = check_dist(dist)
    build.mkdir(exist_ok=True)
    # Replace the complete tree so an older entry, worker or chunk cannot survive.
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        site = Path(tmp) / "site"
        for path in files:
            (site / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(dist / path, site / path)
        check_dist(site)
        shutil.copyfile(headers, site / "_headers")
        write_worker(site, deploy, files, recovery)
        if output.exists():
            output.rename(Path(tmp) / "previous")
        site.rename(output)
    print(f"Prepared {len(files) + 1} files and _headers in {output}" + (" (recovery worker)" if recovery else ""))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--recovery", action="store_true", help="stage the worker that retires the installed release")
    parser.add_argument("--check-hosted", type=Path, help="check a host-served folder without staging the site")
    parser.add_argument("--replacing", action="store_true", help="allow an existing hosted build from before sound")
    args = parser.parse_args()
    if args.replacing and not args.check_hosted:
        parser.error("--replacing requires --check-hosted")
    try:
        if args.check_hosted:
            files = check_dist(args.check_hosted, hosted=True, replacing=args.replacing)
            print(f"Checked {len(files)} hosted files in {args.check_hosted}")
        else:
            prepare(Path(__file__).resolve().parents[1], recovery=args.recovery)
    except (OSError, ValueError) as error:
        raise SystemExit(f"Cannot prepare web site: {error}") from error
