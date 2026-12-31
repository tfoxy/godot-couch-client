"""A local host over HTTPS and WSS that answers at once, and ends each picture for its shape."""
import argparse
import base64
import hashlib
import http.server
import json
from pathlib import Path
import ssl
import statistics
import subprocess
import sys
import threading
import time

OFFER = "/client/session/offer.json?minor=1&lang=en"
PROFILE = "/client/session/profile.json?minor=1"
ROUTE = "00112233445566778899aabbccddeeff"
CONTROLS = json.dumps(dict(schema=1, settings=[], presets=[], actions=[], seats=[],
                           gestures=dict(drag=True, peek=True, scroll=True))).encode()


def offer(profile):
    layers = [
        dict(layer="C", requires=["stream"], fallback="Live view required",
             features=[dict(id="view", label="Live view")]),
        dict(layer="B", requires=["profile", "movement"], fallback="Live view only",
             features=[dict(id="controls", label="Controls")], schema=1,
             bytes=len(profile), sha256=hashlib.sha256(profile).hexdigest()),
    ]
    return json.dumps(dict(sessionVersion=1, minor=1, gameId="fixture", streamVersions=[24],
                           autoSeat=True, hostLobby=False, aspect=True, layers=layers)).encode()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def log_message(self, *args):
        pass

    def profile(self):
        # One byte of the same length changes with each join, or never.
        return CONTROLS + (b"\n" if self.server.changing and self.server.joins % 2 else b" ")

    def do_GET(self):
        self.close_connection = True
        if self.path == "/client/session/control":
            self.control()
            return
        body = {OFFER: offer(self.profile()), PROFILE: self.profile()}[self.path]
        self.send_response(200)
        self.send_header("Connection", "close")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def receive(self):
        head = self.rfile.read(2)
        if len(head) < 2 or head[0] & 15 == 8:
            return None
        size = head[1] & 127
        if size == 126:
            size = int.from_bytes(self.rfile.read(2), "big")
        mask = self.rfile.read(4)
        return json.loads(bytes(b ^ mask[i % 4] for i, b in enumerate(self.rfile.read(size))))

    def send(self, generation, **record):
        data = json.dumps(dict(record, viewGeneration=generation)).encode()
        length = bytes([len(data)]) if len(data) < 126 else bytes([126]) + len(data).to_bytes(2, "big")
        self.wfile.write(b"\x81" + length + data)

    def control(self):
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        join = self.receive()
        assert join["type"] == "join", join
        generation = join["viewGeneration"]
        self.server.joins += 1
        base = "/render-stream/" + ROUTE
        self.send(generation, type="seat", seatId="01")
        self.send(generation, type="stream", presentationRevision=5,
                  descriptor=dict(url=base + "/ws", resourceBase=base, token="cd" * 32, protocol=24,
                                  presentation=[1280, 720]))
        # Long enough for the client to have its first picture.
        time.sleep(0.2)
        try:
            self.send(generation, type="ending", reason="presentation")
            while self.receive() is not None:
                pass
        except OSError:
            pass


def serve(out, changing):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(out / "project" / "test.crt", out / "key.pem")
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    server.changing, server.joins = changing, 0
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def report(label, column, samples):
    frames = [s[column] for s in samples]
    ms = [s[column + 1] / 1000 for s in samples]
    print(f"  {label}: median {statistics.median(frames):g} frames ({min(frames)}-{max(frames)}), "
          f"{statistics.median(ms):.1f} ms ({min(ms):.1f}-{max(ms):.1f})")


def measure(editor, out):
    """The way back at 60 frames a second, with the profile kept and with a new one."""
    passed = 0
    for changing in (False, True):
        server = serve(out, changing)
        try:
            # `timeout` rather than run()'s own, so that a hung run keeps its output.
            result = subprocess.run(
                ["timeout", "60", editor, "--headless", "--path", out / "project", "--max-fps", "60", "-s",
                 "res://session_return_test.gd", "--", f"https://127.0.0.1:{server.server_port}"],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        finally:
            server.shutdown()
            server.server_close()
        samples = [[int(v) for v in line.split()[1:]] for line in result.stdout.splitlines()
                   if line.startswith("RETURN ")]
        name = "new profile" if changing else "kept profile"
        print(f"{name}: {len(samples)} changes")
        if result.returncode or len(samples) != 20 or "ERROR:" in result.stdout or "WARNING:" in result.stdout:
            print(result.stdout)
            continue
        report("ending to join", 0, samples)
        report("join to description", 2, samples)
        passed += 1
    print(f"Session return: {passed} passed, {2 - passed} failed")
    return passed == 2


parser = argparse.ArgumentParser()
parser.add_argument("editor")
parser.add_argument("out", type=Path)
args = parser.parse_args()
sys.exit(0 if measure(args.editor, args.out) else 1)
