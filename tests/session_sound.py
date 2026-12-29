"""The native client's sound against Scenewire's live host and its synthetic audio.

The couch fixture host offers no sound, so a control stub here serves the offer and the
control records, points the stream at `rs_live_host --audio-demo` and forwards the relay,
over TLS for an `https` host. Each client runs in its own headless compositor with a dummy
audio driver.

The cases depend on nothing of each other, so each has its own process, stub, live host,
ports and folders."""
import base64
import contextlib
import hashlib
import json
import multiprocessing
import os
from pathlib import Path
import shutil
import signal
import socket
from socketserver import BaseRequestHandler, ThreadingTCPServer
import ssl
import subprocess
import sys
from threading import Lock, Thread

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
from session_http import _relay

for name in list(os.environ):
    if name.startswith(("GRC_", "RS_")) or name in (
            "DISPLAY", "WAYLAND_DISPLAY", "COUCHCLIENT_WEBTRANSPORT", "COUCHCLIENT_AUDIO"):
        del os.environ[name]

editor, directory, stream = sys.argv[1:]
out, rs = Path(directory) / "sound", Path(stream)
project = Path(directory) / "project"
VIEW_TOKEN = "5a" * 32
ROUTE = "00112233445566778899aabbccddeeff"
# A window's size and what carries the view: WebTransport, the relay after a closed UDP
# port, the relay of a host that offers no WebTransport, or the relay of an `https` host.
CASES = [("1280x720", "wt"), ("2400x1080", "wt"), ("1080x2400", "wt"),
         ("1280x720", "closed"), ("1280x720", "relay"), ("1280x720", "https")]
# The authority that both Godot and the track are told to trust, and its server certificate.
authority, authority_key = project / "sound.crt", out / "authority.key"
cert, key = out / "server.crt", out / "server.key"


class Stub(ThreadingTCPServer):
    """A session host with one seat, whose stream and sound are the live host's."""

    daemon_threads = True

    def __init__(self, *, web_transport, secure):
        super().__init__(("127.0.0.1", 0), Handler)
        self.web_transport = web_transport
        self.tls = None
        if secure:
            self.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.tls.load_cert_chain(cert, key)
        # The certificate names `localhost`.
        self.origin = f"{'https://localhost' if secure else 'http://127.0.0.1'}:{self.server_address[1]}"
        # The sound's files that the relay has delivered.
        self.sound_files = 0
        self.ws_port = self.wt_port = 0
        self.certificate = self.credential = ""
        self.control = None
        self.generation = 0
        self.sending = Lock()
        self.asked = []
        self.failures = []

    def get_request(self):
        client, address = super().get_request()
        if self.tls:
            # The handshake is left to the connection's own thread.
            client = self.tls.wrap_socket(client, server_side=True, do_handshake_on_connect=False)
        return client, address

    def offer(self):
        offered = {"webTransport": True} if self.web_transport else {}
        return {"sessionVersion": 1, "minor": 1, "gameId": "fixture", "streamVersions": [24],
                "autoSeat": True, "hostLobby": False, "hostShaders": True, **offered,
                "audio": True, "layers": [{"layer": "C", "features": [{"id": "view", "label": "Live view"}],
                                           "fallback": "Live view required", "requires": ["stream"]}]}

    def send(self, record):
        data = json.dumps(dict(record, viewGeneration=self.generation)).encode()
        length = len(data)
        header = bytes([0x81, length]) if length < 126 else bytes([0x81, 126]) + length.to_bytes(2, "big")
        with self.sending:
            self.control.sendall(header + data)

    def record(self, message):
        kind = message["type"]
        if kind == "join":
            if message.get("audio") is not True or message.get("webTransport", False) is not self.web_transport:
                raise ValueError(f"The join does not ask for what was offered: {message}")
            self.generation = message["viewGeneration"]
            base = "/render-stream/" + ROUTE
            carrier = {"webTransport": {"port": self.wt_port, "certificateHashes": [self.certificate]}} \
                if self.web_transport else {}
            self.send({"type": "seat", "seatId": "01"})
            self.send({"type": "access", "allowed": True})
            self.send({"type": "stream", "presentationRevision": 5, "descriptor": {
                "url": base + "/ws", "resourceBase": base, "token": VIEW_TOKEN, "protocol": 24,
                "presentation": [1920, 1080], "audio": {"token": self.credential}, **carrier}})
            self.send({"type": "settings", "values": {"refreshRate": 60}})
        elif kind == "audio":
            self.asked.append(message["on"])
            self.send({"type": "audio", "state": "on" if message["on"] else "off"})


class Handler(BaseRequestHandler):
    def handle(self):
        try:
            data = b""
            while b"\r\n\r\n" not in data:
                chunk = self.request.recv(65536)
                if not chunk:
                    return
                data += chunk
            head, _, rest = data.partition(b"\r\n\r\n")
            lines = head.decode("latin1").split("\r\n")
            path = lines[0].split(" ")[1].partition("?")[0]
            headers = {name.lower(): value.strip() for name, _, value in (line.partition(":") for line in lines[1:])}
            if path == "/client/session/offer.json":
                self.reply(json.dumps(self.server.offer()).encode())
            elif path == "/client/session/control":
                self.control(headers["sec-websocket-key"], rest)
            elif path.startswith("/render-stream/" + ROUTE + "/"):
                self.forward(lines, path.removeprefix("/render-stream/" + ROUTE), rest)
            else:
                self.request.sendall(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            return
        except Exception as error:
            self.server.failures.append(error)

    def reply(self, body):
        self.answer(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n"
                    b"Content-Length: %d\r\n\r\n%s" % (len(body), body))

    def answer(self, response):
        """The whole of a connection's one response."""
        self.request.sendall(response)
        if self.server.tls:
            # Godot takes a TLS connection that just closes for a failed one.
            with contextlib.suppress(OSError):
                self.request.unwrap()

    def forward(self, lines, path, rest):
        """The relay: the sockets of the stream and of the sound, and one request at a time
        for the files of both."""
        upgrade = path == "/ws"
        target = "/render-stream" if upgrade else path
        kept = [line for line in lines[1:] if not line.lower().startswith(("host:", "connection:") if not upgrade
                                                                         else ("host:",))]
        kept.append(f"Host: 127.0.0.1:{self.server.ws_port}")
        if not upgrade:
            kept.append("Connection: close")
        request = "\r\n".join([f"GET {target} HTTP/1.1", *kept, "", ""]).encode("latin1")
        with socket.create_connection(("127.0.0.1", self.server.ws_port), timeout=5) as host:
            host.sendall(request + rest)
            if upgrade:
                _relay(self.request, host)
                return
            response = b"".join(iter(lambda: host.recv(65536), b""))
        self.answer(response)
        head, _, body = response.partition(b"\r\n\r\n")
        # The sound's files are WAVs, and the picture has none.
        if head.startswith(b"HTTP/1.1 200 ") and body.startswith(b"RIFF"):
            self.server.sound_files += 1

    def control(self, key, buffered):
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        self.request.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                             b"Sec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        self.server.control = self.request
        buffer = bytearray(buffered)

        def read(count):
            while len(buffer) < count:
                chunk = self.request.recv(65536)
                if not chunk:
                    raise ConnectionResetError
                buffer.extend(chunk)
            taken = bytes(buffer[:count])
            del buffer[:count]
            return taken

        while True:
            first, second = read(2)
            length = second & 0x7F
            if length > 125:
                length = int.from_bytes(read(2 if length == 126 else 8), "big")
            mask = read(4)
            payload = bytes(byte ^ mask[index % 4] for index, byte in enumerate(read(length)))
            if first & 0x0F == 8:
                return
            if first & 0x0F == 1:
                self.server.record(json.loads(payload))


@contextlib.contextmanager
def live_host(stub, logdir):
    """Scenewire's live host, with both carriers and the synthetic sound."""
    evidence = logdir / "evidence"
    evidence.mkdir()
    # The demo's automatic start/stop pair can end before the receiver asks
    # for the sample. Keep a looping voice active so the WAV is required.
    commands = logdir / "audio-commands"
    commands.write_text("start\n")
    command = [rs / "capture/build/rs_live_host", "--carriers=ws,wt", f"--audio-commands={commands}",
               f"--net-module={rs / 'capture/build/librender_stream_net.so'}", "--audio-demo", "--benchmark=24", "--items=256",
               f"--token={VIEW_TOKEN}", f"--evidence-dir={evidence}", "--track-keepalive-ms=30000"]
    environment = dict(os.environ, GRC_LIVE_ALLOWED_ORIGINS=stub.origin)
    with (logdir / "host.log").open("w") as log, subprocess.Popen(
            command, env=environment, stdout=subprocess.PIPE, stderr=log, text=True) as host:
        drain = None
        try:
            values = {}
            signal.alarm(20)
            for line in host.stdout:
                log.write(line)
                name, _, value = line.strip().partition(" ")
                values[name] = value
                if "RS_LIVE_HOST_CERT_SHA256" in values:
                    break
            else:
                raise RuntimeError(f"The live host did not start: {log.name}")
            signal.alarm(0)
            # Its pipe is drained for as long as it runs.
            drain = Thread(target=shutil.copyfileobj, args=(host.stdout, log), daemon=True)
            drain.start()
            stub.ws_port = int(values["RS_LIVE_HOST_PORT"])
            stub.wt_port = int(values["RS_LIVE_HOST_WT_PORT"])
            stub.certificate = values["RS_LIVE_HOST_CERT_SHA256"]
            stub.credential = (evidence / "live-track-audio-token").read_text().strip()
            yield
        finally:
            signal.alarm(0)
            host.terminate()
            try:
                host.wait(10)
            except subprocess.TimeoutExpired:
                host.kill()
            # The log is closed only after the last of the pipe is in it.
            if drain:
                drain.join(10)
            # Credentials are no evidence.
            for secret in evidence.glob("*-token"):
                secret.unlink()


def certificates():
    """A host's chain: an authority and a server certificate that it signs. The track takes
    no certificate that is its own authority as a server's."""
    def make(subject, keyfile, certfile, *extra):
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                        "-subj", subject, "-keyout", keyfile, "-out", certfile, *extra],
                       stderr=subprocess.PIPE, check=True)

    make("/CN=Sound fixture authority", authority_key, authority)
    make("/CN=localhost", key, cert, "-CA", authority, "-CAkey", authority_key,
         "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "subjectAltName=DNS:localhost")


def timed_out(*_):
    raise TimeoutError("The sound check exceeded its deadline")


def play(size, mode):
    logdir = out / (size if mode == "wt" else mode)
    logdir.mkdir(parents=True)
    width, height = size.split("x")
    stub = Stub(web_transport=mode in ("wt", "closed"), secure=mode == "https")
    worker = Thread(target=stub.serve_forever)
    worker.start()
    try:
        with live_host(stub, logdir), socket.socket(type=socket.SOCK_DGRAM) as silent:
            if mode == "closed":
                # Bound and never read: the client's packets get no answer.
                silent.bind(("127.0.0.1", 0))
                stub.wt_port = silent.getsockname()[1]
            command = ["gamescope", "--backend", "headless", "-W", width, "-H", height, "-w", width, "-h", height,
                       "--", "sh", "-c", 'status=$1; shift; "$@"; echo $? > "$status"', "fixture", logdir / "exit",
                       editor, "--display-driver", "x11", "--audio-driver", "Dummy", "--path", project,
                       "--max-fps", "30", "--resolution", size, "--script", "res://session_sound_native_test.gd",
                       "--", stub.origin, logdir, mode, str(stub.wt_port)]
            environment = dict(os.environ, XDG_SESSION_TYPE="x11", XDG_DATA_HOME=str(logdir / "data"))
            passed = 0
            signal.alarm(90)
            with (logdir / "client.log").open("w") as log, subprocess.Popen(
                    command, env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                    start_new_session=True) as client:
                try:
                    for line in client.stdout:
                        log.write(line)
                        log.flush()
                        if line.startswith(("SCRIPT ERROR:", "ERROR:", "FAIL ")):
                            raise RuntimeError(f"{line.strip()} in {log.name}")
                        if line.strip() == "fixture unavailable":
                            stub.send({"type": "audio", "state": "unavailable"})
                        if line.startswith("Sound check passed "):
                            passed = int(line.split()[-1])
                    client.wait()
                finally:
                    signal.alarm(0)
                    if client.poll() is None:
                        os.killpg(client.pid, signal.SIGKILL)
            # Some gamescope versions crash in shutdown after the child exits.
            if not passed or (logdir / "exit").read_text().strip() != "0":
                raise RuntimeError(f"Sound checks failed in {logdir / 'client.log'}")
    finally:
        stub.shutdown()
        worker.join()
        stub.server_close()
    if stub.failures:
        raise stub.failures[0]
    # Off and on again, in one case a volume of 0 and back, then an unasked `unavailable`,
    # which needs no record.
    expected = [True, False, True] + ([False, True] if mode == "relay" else [])
    if stub.asked != expected:
        raise RuntimeError(f"Expected the records {expected}, got {stub.asked} in {logdir}")
    # Over the relay the track fetches its files from the host's origin.
    if mode != "wt" and not stub.sound_files:
        raise RuntimeError(f"No file of the sound came over the relay in {logdir}")
    print(f"Sound {mode} {size} checks={passed} records={len(stub.asked)} files={stub.sound_files}", flush=True)


signal.signal(signal.SIGALRM, timed_out)
out.mkdir()
certificates()
# The last setting of a key holds, so this one replaces an earlier fixture's.
with (project / "project.godot").open("a") as config:
    config.write('\n[network]\ntls/certificate_bundle_override="res://sound.crt"\n')
workers = [multiprocessing.get_context("fork").Process(target=play, args=case) for case in CASES]
try:
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
finally:
    authority_key.unlink(missing_ok=True)
    key.unlink(missing_ok=True)
if any(worker.exitcode for worker in workers):
    raise SystemExit("Sound runs failed")
