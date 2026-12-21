"""Stage the production Vite entry and its installed receiver at the root of a dedicated site."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import tempfile


# Keep host applications, service workers, development fixtures and source maps out
# of the site. A changed production layout needs an explicit packaging review.
ASSETS = (
    "index.js", "index.css", "couch_client_core_wasm_bg.wasm",
    "guest_validator.js", "guest_validator_bg.wasm", "predictor-worker.js",
    "client.js", "webtransport.js",
)
RECEIVER = {
    "glue": "rs_gsw_wasm_client.js", "wasm": "rs_gsw_wasm_bg.wasm",
    "basis_worker": "basis-worker.js", "basis_wasm": "basis_transcoder.wasm",
}


def check_dist(dist):
    if dist.is_symlink() or any(p.is_symlink() for p in dist.rglob("*")):
        raise ValueError("web/dist must not contain links")
    files = {p.relative_to(dist).as_posix() for p in dist.rglob("*") if p.is_file()}
    expected = {"index.html", "receiver/build.json", *("receiver/" + name for name in RECEIVER.values())}
    html = (dist / "index.html").read_text(encoding="utf-8")
    for asset in ASSETS:
        name, ext = asset.split(".")
        pattern = rf"assets/{name}-[A-Za-z0-9_-]+\.{ext}"
        matches = [path for path in files if re.fullmatch(pattern, path)]
        if len(matches) != 1:
            raise ValueError(f"Expected one production asset for {asset}")
        path = matches[0]
        if name == "index" and f'"/{path}"' not in html:
            raise ValueError(f"Entry does not reference {path}")
        expected.add(path)
    if files != expected:
        raise ValueError(f"Unexpected or missing site files: {sorted(files ^ expected)}")
    for path in files:
        if not (dist / path).stat().st_size:
            raise ValueError(f"Empty site file: {path}")
    manifest = json.loads((dist / "receiver/build.json").read_text(encoding="utf-8"))
    if (not isinstance(manifest, dict) or manifest.get("schema") != "render-stream-client-core/1"
            or not RECEIVER.items() <= manifest.items()):
        raise ValueError("Unexpected receiver asset paths")
    wasm = (dist / "receiver" / RECEIVER["wasm"]).read_bytes()
    if manifest.get("wasm_bytes") != len(wasm) or manifest.get("wasm_sha256") != hashlib.sha256(wasm).hexdigest():
        raise ValueError("Receiver Wasm does not match its build manifest")
    return files


def prepare(root):
    dist = root / "web/dist"
    headers = root / "web/deploy/_headers"
    build = root / "build"
    output = build / "web"
    if any(p.is_symlink() for p in (root / "web", headers.parent, headers, build, output)):
        raise ValueError("Refusing linked deployment paths")
    files = check_dist(dist)
    build.mkdir(exist_ok=True)
    # Replace the complete tree so an older entry, worker or chunk cannot survive.
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        site = Path(tmp) / "site"
        for path in files:
            (site / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(dist / path, site / path)
        shutil.copyfile(headers, site / "_headers")
        if output.exists():
            output.rename(Path(tmp) / "previous")
        site.rename(output)
    print(f"Prepared {len(files)} files and _headers in {output}")


if __name__ == "__main__":
    try:
        prepare(Path(__file__).resolve().parents[1])
    except (OSError, ValueError) as error:
        raise SystemExit(f"Cannot prepare web site: {error}") from error
