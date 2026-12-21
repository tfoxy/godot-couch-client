"""Serve one sequence of HTTPS responses to a staged native session."""
import http.server
import json
from pathlib import Path
import ssl
import subprocess
import sys
import threading

editor, directory = sys.argv[1:]
project = Path(directory) / "project"
cert = project / "test.crt"
key = Path(directory) / "test.key"
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
                "-keyout", key, "-out", cert], stderr=subprocess.PIPE, check=True)
with (project / "project.godot").open("a") as settings:
    settings.write('\n[network]\ntls/certificate_bundle_override="res://test.crt"\n')

offer = json.dumps(dict(sessionVersion=1, gameId="example", streamVersions=[24], autoSeat=True,
                        hostLobby=False, layers=[dict(layer="C", features=[dict(id="stream", label="Stream")],
                                                     fallback="Stream required", requires=["stream"])])).encode()
responses = [(404, b""), (410, b""), (403, b""), (302, b""), (200, b"<html>"),
             (200, b"\xef\xbb\xbf" + offer), (200, b" " * 16385), (200, offer), (200, b"abc"), (200, b"xyz")]
paths = []


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        paths.append(self.path)
        code, body = responses[len(paths) - 1] if len(paths) <= len(responses) else (500, b"")
        self.send_response(code)
        if code == 302:
            self.send_header("Location", "/unexpected")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        subprocess.run([editor, "--headless", "--path", project, "-s", "res://session_boundary_test.gd",
                        "--", f"https://127.0.0.1:{server.server_port}"], check=True, timeout=40)
    finally:
        server.shutdown()
        thread.join()
if paths != ["/client/session/offer.json"] * 8 + ["/client/session/profile.json"] * 2:
    raise RuntimeError(f"Unexpected requests: {paths}")
