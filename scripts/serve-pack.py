#!/usr/bin/env python3
"""Serve the built client-pack directory (loopback by default)."""
import argparse
import base64
from functools import partial
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import struct
import subprocess


MANIFEST = "/client-pack/manifest.json"


class PackHandler(SimpleHTTPRequestHandler):
    def do_GET(self):
        if not re.fullmatch(r"/client-pack/(manifest\.json|[0-9a-f]{64}\.pck)", self.path):
            self.send_error(404)
            return
        response = self.server.fixture_responses.get(self.path)
        if response is not None:
            body, content_type = response
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()


def add_fixture_file(pck):
    """Append a new directory with one harmless out-of-prefix file."""
    file_base, directory = struct.unpack_from("<QQ", pck, 24)
    count, = struct.unpack_from("<I", pck, directory)
    payload = b"Desktop directory-check fixture.\n"
    name = b"outside.txt\0"
    entry = struct.pack("<I", len(name)) + name + struct.pack(
        "<QQ16sI", len(pck) - file_base, len(payload), hashlib.md5(payload).digest(), 0,
    )
    header_and_data = bytearray(pck)
    struct.pack_into("<Q", header_and_data, 32, len(pck) + len(payload))
    return header_and_data + payload + struct.pack("<I", count + 1) + entry + pck[directory + 4:]


def fixture_responses(directory, mode):
    envelope = json.loads((directory / "client-pack/manifest.json").read_bytes())
    if mode == "tampered-manifest":
        signature = bytearray(base64.b64decode(envelope["signature"]))
        signature[0] ^= 1
        envelope["signature"] = base64.b64encode(signature).decode("ascii")
        return {MANIFEST: (json.dumps(envelope).encode(), "application/json")}

    # Sign negative HTTP fixtures with the public test key so they reach the
    # requested shell check. The signing CLI always validates the source PCK.
    inner = json.loads(base64.b64decode(envelope["manifest"]))
    pck = (directory / "client-pack" / (inner["sha256"] + ".pck")).read_bytes()
    if mode == "bad-sha":
        inner["sha256"] = "0" * 64
    else:
        pck = add_fixture_file(pck)
        inner["sha256"] = hashlib.sha256(pck).hexdigest()
        inner["size"] = len(pck)

    key = Path(__file__).resolve().parents[1] / "docs/vectors/test-only-key.pem"
    raw = json.dumps(inner, separators=(",", ":")).encode()
    signature = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key], input=raw, stdout=subprocess.PIPE, check=True,
    ).stdout
    envelope["manifest"] = base64.b64encode(raw).decode("ascii")
    envelope["signature"] = base64.b64encode(signature).decode("ascii")
    return {
        MANIFEST: (json.dumps(envelope).encode(), "application/json"),
        "/client-pack/" + inner["sha256"] + ".pck": (pck, "application/octet-stream"),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=Path(__file__).resolve().parent.parent / "build")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--bad-sha", action="store_const", const="bad-sha", dest="fixture",
                       help="test-only: serve a signed manifest with an incorrect pack hash")
    modes.add_argument("--fixture", choices=("tampered-manifest", "out-of-prefix"),
                       help="test-only: serve a refusal fixture")
    args = parser.parse_args()
    if not (args.directory / "client-pack/manifest.json").is_file():
        parser.error("build output has no client-pack/manifest.json")
    responses = fixture_responses(args.directory, args.fixture) if args.fixture else {}
    server = ThreadingHTTPServer((args.host, args.port), partial(PackHandler, directory=str(args.directory)))
    server.fixture_responses = responses
    print(f"pack server: http://{args.host}:{server.server_port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
