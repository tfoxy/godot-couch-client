"""Use the standalone host's absent pack root and real relay. Never launch on a desktop.

The relay runs, the WebTransport run and the closed UDP port run depend on nothing of each other,
so each has its own process, hub, ports and folders."""
import contextlib
import functools
import json
import multiprocessing
import os
from pathlib import Path
import re
import resource
import signal
import socket
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
from session_http import before_join, check_key_edges, native_http, probe_offers, requests

resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
for name in list(os.environ):
    if name.startswith(("GRC_", "RS_", "SESSION_HOST_WT_")) or name in (
            "DISPLAY", "WAYLAND_DISPLAY", "COUCHCOOP_SESSION_WEBTRANSPORT", "COUCHCLIENT_WEBTRANSPORT"):
        del os.environ[name]

editor, directory, stream, fixture = sys.argv[1:5]
identity_only = sys.argv[5:] == ["--identity-only"]
out, rs = Path(directory), Path(stream)
project = out / "project"
cert, key = project / "test.crt", out / "test.key"
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                "-keyout", key, "-out", cert], stderr=subprocess.PIPE, check=True)
with (project / "project.godot").open("a") as config:
    config.write('\n[network]\ntls/certificate_bundle_override="res://test.crt"\n')


@contextlib.contextmanager
def process(command, **env):
    with subprocess.Popen(command, env=dict(os.environ, **env), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, start_new_session=True) as child:
        try:
            yield child
        finally:
            if child.returncode is None:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(child.pid, signal.SIGTERM)
                try:
                    child.wait(5)
                except subprocess.TimeoutExpired:
                    os.killpg(child.pid, signal.SIGKILL)


def read_until(child, log, pattern):
    for line in child.stdout:
        log.write(line)
        log.flush()
        match = re.search(pattern, line)
        if match:
            return match
    raise RuntimeError(f"Missing {pattern} in {log.name}")


def timed_out(*_):
    raise TimeoutError("Native session fixture exceeded its deadline")


def play(size, logdir, args, fixture_line):
    """Runs the native client in its own headless compositor and returns its passed checks."""
    width, height = size.split("x")
    command = ["gamescope", "--backend", "headless", "-W", width, "-H", height, "-w", width, "-h", height,
               "--", "sh", "-c", 'status=$1; shift; "$@"; echo $? > "$status"', "fixture", logdir / "exit",
               editor, "--display-driver", "x11", "--audio-driver", "Dummy", "--path", project, "--max-fps", "30", "--resolution", size,
               "--script", "res://session_native_test.gd", "--", *args]
    with process(command, XDG_SESSION_TYPE="x11", XDG_DATA_HOME=str(logdir / "data")) as client, \
            (logdir / "client.log").open("w") as rendered:
        passed = 0
        for line in client.stdout:
            rendered.write(line)
            rendered.flush()
            if line.startswith(("SCRIPT ERROR:", "ERROR:", "FAIL ")):
                raise RuntimeError(f"{line.strip()} in {rendered.name}")
            if line.startswith("fixture "):
                fixture_line(client, line.split()[1])
            if line.startswith("Native session passed "):
                passed = int(line.split()[-1])
        # Some gamescope versions crash in shutdown after the child exits.
        # Read the actual editor status independently of the compositor.
        client.wait()
        if not passed or (logdir / "exit").read_text().strip() != "0":
            raise RuntimeError(f"Native checks failed in {rendered.name}")
    return passed


def stop(host, log):
    host.stdin.write("stop\n")
    host.stdin.flush()
    log.write(host.stdout.read())
    if host.wait():
        raise RuntimeError(f"Host failed in {log.name}")


def run(size, late, port, evidence, *, http=False):
    logdir = (out / "http" if http else out) / size
    logdir.mkdir(parents=True)
    args = ["dotnet", fixture, "session-host", cert, key, str(port), evidence / "live-token", "1920", "1080"]
    if late:
        args.append("late")
    with process(args) as host, (logdir / "host.log").open("w") as log, contextlib.ExitStack() as stack:
        def read(pattern):
            return read_until(host, log, pattern)

        listener = int(read(r"session ready (\d+)")[1])
        # A selected picture enables delivered-action logging. C never publishes profile objects.
        host.stdin.write("picture 1 1\n")
        host.stdin.flush()
        address = f"https://localhost:{listener}"
        if http:
            probe_offers(listener, cert, profile=False)
            address = stack.enter_context(native_http(listener, profile=False))
            joins = iter([0, 3])  # Replacement and resume reuse the confirmed host.

        previous = None
        before_refusal = None

        def fixture_line(client, action):
            nonlocal previous, before_refusal
            if action == "before_join":
                before_join(host, read, client, next(joins))
                return
            if action in ("deny", "allow"):
                host.stdin.write(action + "\n")
                host.stdin.flush()
                read(rf"^session {action} receipts=4 ")
                if action == "deny":
                    before_refusal = requests(host, read)
                    if before_refusal["control"] != 4:
                        raise RuntimeError(f"Unexpected requests before refusal: {before_refusal}")
                client.stdin.write("D\n" if action == "deny" else "A\n")
                client.stdin.flush()
                return
            if action == "submitted":
                if not late:
                    return
                action = "attempt"
            if action in ("revoke", "revoked"):
                # Sample immediately around access loss, before Leave can cancel anything.
                host.stdin.write("allow\n")
                host.stdin.flush()
                count = int(read(r"^session allow .* cancellations=(\d+)")[1])
                if action == "revoked":
                    if count != previous + 1:
                        raise RuntimeError("Revocation did not cancel held input")
                    client.stdin.write("R\n")
                    client.stdin.flush()
                    return
                previous = count
            host.stdin.write(action + "\n")
            host.stdin.flush()

        passed = play(size, logdir, [address, logdir], fixture_line)
        counts = requests(host, read)
        if (counts != dict(before_refusal, offer=before_refusal["offer"] + 1, control=5)
                or counts["profile"] or counts["predictor"] or not counts["relay"]
                or (http and (next(joins, None) is not None or counts["offer"] < 7))):
            raise RuntimeError(f"Unexpected playback requests: {counts}")
        stop(host, log)
    transcript = (logdir / "host.log").read_text()
    check_key_edges(transcript.partition("session replace ")[0], "KeyC", [True, False])
    if "KeyP" in transcript:
        raise RuntimeError(f"Input crossed the replacement in {log.name}")
    resumed = transcript.partition("session receipt 3")[2].partition("session allow ")[0]
    check_key_edges(resumed, "KeyA", [True])
    receipts = re.findall(r"session receipt (\d+)", transcript)
    if "session pack requests 0" not in transcript:
        raise RuntimeError(f"Expected zero pack requests in {log.name}")
    if receipts != ["1", "2", "3", "4"] or "session release 4" not in transcript:
        raise RuntimeError(f"Expected one receipt and release per generation in {log.name}: {transcript}")
    if http:
        print(f"HTTP C native {size} checks={passed} receipts=4 balanced=1 predictors=0 packs=0", flush=True)
        return
    print(f"{size} late={late} checks={passed} receipts={len(receipts)} packs=0", flush=True)


@contextlib.contextmanager
def hub(port, directory, **env):
    """A capture fixture that serves `port`, and its evidence folder."""
    evidence = directory / "evidence"
    evidence.mkdir(parents=True)
    # The fixture host connects its relay from this origin too.
    os.environ["GRC_LIVE_ALLOWED_ORIGINS"] = f"http://127.0.0.1:{port}"
    binary = Path.home() / ".cache/godot-render-stream/templates/4.5.1-stable/linux_release.x86_64"
    signal.alarm(40)
    try:
        with process([binary, "--headless", "--max-fps", "30", "--path", rs / "fixtures/capture-scale"],
                     RS_FIXTURE_ARM="born", RS_FIXTURE_QUIT_FRAME="9000", RS_SCALE_TEXTURES="12",
                     RS_SCALE_TEX_W="128", RS_SCALE_TEX_H="128", RS_SCALE_FLOAT_TEXTURES="0",
                     RS_SCALE_ITEMS="500", RS_SCALE_MATERIALS="20", RS_SCALE_MESHES="8",
                     GRC_EXTENSION=str(rs / "capture/build/render_stream_capture.gdextension"),
                     GRC_CALIBRATION=str(rs / "calibration/godot-4.5.1-stable-linux-release.json"),
                     GRC_MODE="arm", GRC_ADOPT="arm", GRC_EVIDENCE_DIR=str(evidence),
                     GRC_UNKNOWN_ITEM="skip", GRC_TEXTURE_DECODE="engine", GRC_TEXTURE_WORKERS="2",
                     GRC_STREAM_VERSION="24", GRC_SHADER_POLICY="parametersOnly",
                     GRC_ROOT_SIZE="presentation:1920x1080", GRC_LIVE_AUTH="token",
                     GRC_LIVE_LISTEN=f"127.0.0.1:{port}", **env) as child, (directory / "hub.log").open("w") as log:
            read_until(child, log, r"live: listening")
            yield evidence
    finally:
        signal.alarm(0)
        (evidence / "resources.jsonl").unlink(missing_ok=True)
        (evidence / "live-token").unlink(missing_ok=True)


def carried(evidence, expected, unused):
    """The hub's counts once the `expected` carrier has served files, and the seconds that took.
    `unused` never connected."""
    # The hub rewrites the file atomically when a connection opens or closes. A close that the
    # forwarding host did not pass on reaches it only at its 30 s idle timeout; until then the
    # player's old connection stays open, so that is a failure here.
    signal.alarm(30)
    started = time.monotonic()
    deadline = started + 5
    while True:
        document = json.loads((evidence / "live-carriers.json").read_text())
        counts = {carrier["name"]: carrier for carrier in document["carriers"]}
        if counts[expected]["resource_gets"]:
            break
        if time.monotonic() > deadline:
            raise RuntimeError(f"The hub counted no closed {expected} connection with files within 5 s: {counts}")
        time.sleep(0.05)
    if not counts[expected]["sessions"] or counts[unused]["sessions"] or counts[unused]["resource_gets"]:
        raise RuntimeError(f"Expected only {expected} to carry the view: {counts}")
    return counts[expected], time.monotonic() - started


def run_relay(port):
    with hub(port, out) as evidence:
        for size in ("1280x720", "2400x1080", "1080x2400"):
            signal.alarm(75)
            run(size, size == "2400x1080", port, evidence)
        signal.alarm(75)
        run("1280x720", False, port, evidence, http=True)


def run_transport(port, *, closed):
    """One HTTP view of a host that offers WebTransport, with its UDP port open or closed."""
    name = "wt-closed" if closed else "wt"
    directory = out / name
    directory.mkdir()
    with hub(port, directory, GRC_LIVE_CARRIERS="ws,wt") as evidence:
        signal.alarm(75)
        env = {"COUCHCOOP_SESSION_WEBTRANSPORT": "shared",
               "SESSION_HOST_WT_HASH": (evidence / "live-cert-sha256").read_text().strip()}
        if closed:
            env["SESSION_HOST_WT_UDP"] = "closed"
        args = ["dotnet", fixture, "session-host", cert, key, str(port), evidence / "live-token", "1920", "1080"]
        with process(args, **env) as host, (directory / "host.log").open("w") as log:
            def read(pattern):
                return read_until(host, log, pattern)

            listener = int(read(r"session ready (\d+)")[1])
            with native_http(listener, profile=False, relay=closed) as address:
                passed = play("1280x720", directory, [address, directory, name, str(listener)],
                              lambda client, _action: before_join(host, read, client, 0))
            counts = requests(host, read)
            if counts["control"] != 1 or bool(counts["relay"]) != closed:
                raise RuntimeError(f"Unexpected {name} requests: {counts}")
            served, counted = carried(evidence, *(("ws", "wt") if closed else ("wt", "ws")))
            stop(host, log)
        transcript = (directory / "host.log").read_text()
        if re.findall(r"session receipt (\d+)", transcript) != ["1"] or "session pack requests 0" not in transcript \
                or "session release 1" not in transcript:
            raise RuntimeError(f"Expected one receipt, one release and no pack request in {log.name}: {transcript}")
        waited = re.search(r"^Stream settled after (\d+) ms$", (directory / "client.log").read_text(), re.M)[1]
    print(f"HTTP C native {name} checks={passed} joins=1 receipts=1 carrier={served['name']} "
          f"sessions={served['sessions']} resource_gets={served['resource_gets']} settled_ms={waited} "
          f"counted_after_s={counted:.2f}", flush=True)


def free_port():
    """A port free for TCP and UDP alike, held until both sockets close."""
    while True:
        tcp, udp = socket.socket(), socket.socket(type=socket.SOCK_DGRAM)
        tcp.bind(("127.0.0.1", 0))
        try:
            udp.bind(("127.0.0.1", tcp.getsockname()[1]))
        except OSError:
            tcp.close()
            udp.close()
            continue
        return tcp.getsockname()[1], tcp, udp


signal.signal(signal.SIGALRM, timed_out)
identity = out / "stream-identity"
identity.mkdir()
signal.alarm(40)
try:
    passed = play("1280x720", identity, ["stream-identity"], lambda *_: None)
    print(f"B native stream identity checks={passed} joins=1 receipts=2", flush=True)
finally:
    signal.alarm(0)
if identity_only:
    key.unlink(missing_ok=True)
    raise SystemExit(0)
groups = [run_relay, functools.partial(run_transport, closed=False), functools.partial(run_transport, closed=True)]
# Every port is held until all are chosen, so no two groups take the same one.
reservations = [free_port() for _ in groups]
workers = [multiprocessing.get_context("fork").Process(target=group, args=(port,))
           for group, (port, _, _) in zip(groups, reservations)]
for _, tcp, udp in reservations:
    tcp.close()
    udp.close()
try:
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
finally:
    key.unlink(missing_ok=True)
if any(worker.exitcode for worker in workers):
    raise SystemExit("Native session runs failed")
