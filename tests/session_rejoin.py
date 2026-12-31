"""Send presentation endings over WSS and count the HTTPS requests between joins."""
import argparse
import base64
import hashlib
import http.server
import json
from pathlib import Path
import ssl
import subprocess
import sys
import threading

OFFER = "/client/session/offer.json?minor=1&lang=en"
PROFILE = "/client/session/profile.json?minor=1"
PREDICTOR = "/client/session/predictor.wasm"
# The gesture profile of the movement fixture.
CONTROLS = json.dumps(dict(schema=1, settings=[], presets=[], actions=[], seats=[],
                           gestures=dict(drag=True, peek=True, scroll=True))).encode()


def spec(data):
    return dict(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())


def files(index, guest):
    # Change just one digest at a time, keeping both lengths constant.
    profile = CONTROLS + (b" " if index < 2 else b"\n")
    predictor = guest + b"\x00\x02\x01" + (b"x" if index < 3 else b"y")  # custom section
    layers = [
        dict(layer="C", requires=["stream"], fallback="Live view required",
             features=[dict(id="view", label="Live view")]),
        dict(layer="B", requires=["profile", "movement"], fallback="Live view only",
             features=[dict(id="controls", label="Controls")], schema=1, **spec(profile)),
        dict(layer="A", requires=["prediction"], fallback="Controls only",
             features=[dict(id="local", label="Prediction")], abi=1, **spec(predictor)),
    ]
    offer = dict(sessionVersion=1, minor=1, gameId="fixture", streamVersions=[24],
                 autoSeat=True, hostLobby=False, aspect=True, layers=layers)
    return {OFFER: json.dumps(offer).encode(), PROFILE: profile, PREDICTOR: predictor}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        self.close_connection = True
        if self.path == "/client/session/control":
            self.control()
            return
        self.server.paths.append(self.path)
        if self.server.cancel and len(self.server.paths) <= 3:
            self.send_response(200)
            self.send_header("Content-Length", "100")
            self.end_headers()
            self.wfile.write(b"{")
            self.connection.settimeout(4)
            try:
                if not self.rfile.read(1):
                    self.server.closed += 1
            except TimeoutError:
                print("FAIL client waited for the server to finish the offer")
            return
        body = files(len(self.server.joins), self.server.guest)[self.path]
        self.send_response(200)
        self.send_header("Connection", "close")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def control(self):
        # One masked text frame from the client, one ending from the host.
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        first, second = self.rfile.read(2)
        assert first == 0x81 and second & 128
        size = second & 127
        if size == 126:
            size = int.from_bytes(self.rfile.read(2), "big")
        mask = self.rfile.read(4)
        record = json.loads(bytes(b ^ mask[i % 4] for i, b in enumerate(self.rfile.read(size))))
        assert record["type"] == "join"
        self.server.joins.append((record["layer"], sorted(self.server.paths)))
        self.server.paths.clear()
        ending = dict(type="ending", reason="presentation", viewGeneration=record["viewGeneration"])
        data = json.dumps(ending).encode()
        self.wfile.write(bytes([0x81, len(data)]) + data)
        self.rfile.read(1)  # Keep the socket open until the client closes it.


def run(args, layer):
    project = args.out / "project"
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(project / "test.crt", args.out / "key.pem")
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
        server.paths, server.joins = [], []
        server.cancel = layer == "cancel"
        server.closed = 0
        server.guest = args.guest.read_bytes()
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            origin = f"https://127.0.0.1:{server.server_port}"
            fps = ["--max-fps", "30"] if args.measure else []
            result = subprocess.run([args.editor, "--headless", "--path", project, *fps,
                                     "-s", "res://session_rejoin_test.gd", "--", origin, layer, "5"],
                                    stdout=subprocess.PIPE, text=True, timeout=30, check=True)
        finally:
            server.shutdown()
            thread.join()
    if server.cancel:
        print(result.stdout, end="")
        print(f"Cancelled {server.closed} of 3 stalled offers")
        return server.closed == 3 and server.paths == [OFFER] * 4 and not server.joins
    samples = [line.split()[1:] for line in result.stdout.splitlines() if line.startswith("REJOIN ")]
    assert len(samples) == 4, result.stdout
    if args.measure:
        for case, (frames, usec) in zip(("same", "profile", "predictor", "same"), samples):
            print(f"{layer} {case}: {frames} frames, {int(usec) / 1000:.1f} ms")
    print(layer, server.joins)
    profile = [PROFILE] if layer != "C" else []
    predictor = [PREDICTOR] if layer == "A" else []
    expected = [(layer, sorted([OFFER] + extra)) for extra in
                (profile + predictor, [], profile, predictor, [])]
    return server.joins == expected


parser = argparse.ArgumentParser()
parser.add_argument("editor")
parser.add_argument("out", type=Path)
parser.add_argument("guest", type=Path)
parser.add_argument("--measure", action="store_true")
args = parser.parse_args()
cases = ["A", "B", "C", "cancel"]
passed = sum(run(args, case) for case in cases)
print(f"Session rejoin: {passed} passed, {len(cases) - passed} failed")
sys.exit(0 if passed == len(cases) else 1)
