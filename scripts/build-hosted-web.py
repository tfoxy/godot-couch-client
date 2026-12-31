"""Build a session host's static files from the installed dependencies."""
import argparse
import hashlib
import html
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
WEB = ROOT / "web"


def run(*command, **env):
    tools = ["mise", "exec", "--"] if shutil.which("mise") else []
    subprocess.run([*tools, *command], check=True, cwd=ROOT, env={**os.environ, **env})


def install_files(site, name, icons):
    entry = site / "hosted.html"
    page = entry.read_text(encoding="utf-8")
    page = page.replace("<title>Couch Client</title>", f"<title>{html.escape(name)}</title>")
    (site / "index.html").write_text(page, encoding="utf-8")
    entry.unlink()
    manifest = json.loads((WEB / "public/manifest.webmanifest").read_text(encoding="utf-8"))
    manifest.update(name=name, short_name=name)
    manifest["icons"] = [icon for icon in manifest["icons"] if icon["purpose"] == "any"]
    (site / "manifest.webmanifest").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    (site / "icons").mkdir()
    for size in (180, 192, 512):
        filename = f"icon-{size}.png"
        default = "apple-touch-180.png" if size == 180 else filename
        source = icons / filename if icons else WEB / "public/icons" / default
        shutil.copyfile(source, site / "icons" / filename)

    policy = (WEB / "deploy/_headers").read_text(encoding="utf-8").splitlines()
    if policy[0] != "/*" or not all(line.startswith("  ") for line in policy[1:]):
        raise ValueError("Expected one site-wide header policy")
    headers = "".join(line.strip() + "\n" for line in policy[1:]).replace("camera=(self)", "camera=()")
    (site / "headers.txt").write_text(headers, encoding="utf-8")
    offline_pages = sorted((WEB / "hosted").glob("offline*.html"))
    digest = hashlib.sha256(headers.encode())
    for page in offline_pages:
        offline = page.read_bytes()
        (site / page.name).write_bytes(offline)
        digest.update(page.name.encode())
        digest.update(offline)
    # Refresh the one cached response when any language or the headers change.
    version = digest.hexdigest()
    worker = (WEB / "hosted/sw.js").read_text(encoding="utf-8")
    (site / "sw.js").write_text(f"// Offline page {version}\n" + worker, encoding="utf-8")


def build(output, name, icons):
    if output.is_symlink():
        raise ValueError("Refusing linked output")
    output = output.absolute()
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists() and any(output.iterdir()):
        # Replace only a complete earlier build, never an arbitrary directory.
        run("python3", "scripts/prepare-web.py", "--check-hosted", output, "--replacing")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        public = Path(tmp) / "public"
        receiver = public / "receiver"
        site = Path(tmp) / "site"
        run("scripts/build-core-wasm.sh", "--without-qr")
        client = Path(os.environ["COUCHCLIENT_SCENEWIRE_ROOT"]) / "packages/render-stream-client"
        run("bash", client / "scripts/build-web.sh", receiver)
        # Version the receiver under its final names, before Vite embeds its URL.
        (receiver / "build.json").rename(receiver / "build.txt")
        run("bash", "web/src/stage-client.sh")
        run("python3", "scripts/third-party-licenses.py", "--hosted", "--out", public / "licenses.txt")
        run("pnpm", "--dir", "web", "exec", "vite", "build", "--mode", "hosted", "--outDir", site, "--emptyOutDir",
            HOSTED_PUBLIC_DIR=str(public))
        install_files(site, name, icons)
        run("python3", "scripts/prepare-web.py", "--check-hosted", site)
        if output.exists():
            output.rename(Path(tmp) / "previous")
        site.rename(output)
    print(f"Prepared hosted web client in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--name", default="Couch Client", help="page title and installed app name")
    parser.add_argument("--icons", type=Path, help="directory of icon-180.png, icon-192.png and icon-512.png")
    args = parser.parse_args()
    try:
        build(args.folder, args.name, args.icons)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Cannot build hosted web client: {error}") from error
