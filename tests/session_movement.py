"""Drive a real profile join and withhold the second picture during local gestures."""
import contextlib
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import resource
import signal
import socket
import ssl
import subprocess
import sys
from threading import Thread
from urllib.request import urlopen

resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
for name in list(os.environ):
    if name.startswith(("GRC_", "RS_")) or name in ("DISPLAY", "WAYLAND_DISPLAY"):
        del os.environ[name]

editor, out, rs, assembly, dist = map(Path, sys.argv[1:])
project = out / "project"
cert, key = project / "test.crt", out / "key.pem"
template = Path.home() / ".cache/godot-render-stream/templates/4.5.1-stable/linux_release.x86_64"
prediction = os.environ.get("SESSION_PREDICTION") == "1"


def deadline(*_):
    raise TimeoutError(f"Movement fixture exceeded its deadline. See {out}")


@contextlib.contextmanager
def launch(path, command, **env):
    with path.open("w", buffering=1) as log, subprocess.Popen(
        command, env=dict(os.environ, **env), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, start_new_session=True,
    ) as child:
        def read(pattern):
            for line in child.stdout:
                log.write(line)
                if match := re.search(pattern, line):
                    return match
            raise RuntimeError(f"Missing {pattern} in {path}")

        def drain():
            for line in child.stdout:
                log.write(line)

        worker = Thread(target=drain, daemon=True)
        try:
            yield child, read, worker
        finally:
            if child.returncode is None:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(child.pid, signal.SIGTERM)
                try:
                    child.wait(5)
                except subprocess.TimeoutExpired:
                    os.killpg(child.pid, signal.SIGKILL)
                    child.wait()
            if worker.is_alive():
                worker.join(5)


def send(child, command):
    child.stdin.write(command + "\n")
    child.stdin.flush()


def player(stack, folder, size, address=None):
    width, height = size.split("x")
    if address is None:
        args = ["node", "web/tests/session-movement.mjs", cert, key, dist, folder, size]
        return stack.enter_context(launch(folder / "client.log", args))
    args = ["gamescope", "--backend", "headless", "-W", width, "-H", height, "-w", width, "-h", height,
            "--", "sh", "-c", 'status=$1; shift; "$@"; echo $? > "$status"', "fixture", folder / "exit",
            editor, "--display-driver", "x11", "--path", project, "--max-fps", "30", "--resolution", size,
            "--script", "res://session_movement_native.gd", "--", address, folder]
    return stack.enter_context(launch(folder / "client.log", args,
                                      XDG_SESSION_TYPE="x11", XDG_DATA_HOME=str(folder / "data")))


def check_host(folder):
    transcript = (folder / "host.log").read_text()
    assert re.findall(r"session receipt (\d+)", transcript) == ["1"], folder
    assert "session pack requests 0" in transcript, folder
    actions = [json.loads(line) for line in re.findall(r"^session delivered (.+)$", transcript, re.M)]
    edges = [action for action in actions if action["kind"] == "button"]
    assert [action["pressed"] for action in edges] == [True, False], actions
    assert any(action["kind"] == "move" for action in actions), actions
    assert all(action["kind"] in ("move", "button") for action in actions), actions
    # Press at the original center, release through the inverse lifted pose.
    for action, y in zip(edges, (540, 660)):
        assert abs(action["x"] - 960) <= 4 and abs(action["y"] - y) <= 4, edges


def run(platform, size):
    folder = out / platform / size
    evidence = folder / "hub"
    evidence.mkdir(parents=True)
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    allowed = f"http://127.0.0.1:{port}"
    signal.alarm(120)
    with launch(folder / "capture.log", [template, "--headless", "--max-fps", "30", "--path", out / "scene"],
                RS_FIXTURE_ARM="born", GRC_EXTENSION=str(rs / "capture/build/render_stream_capture.gdextension"),
                GRC_CALIBRATION=str(rs / "calibration/godot-4.5.1-stable-linux-release.json"),
                GRC_MODE="standby", GRC_ADOPT="arm", GRC_EVIDENCE_DIR=str(evidence),
                GRC_UNKNOWN_ITEM="skip", GRC_TEXTURE_DECODE="engine", GRC_TEXTURE_WORKERS="2",
                GRC_ITEM_META="instance_id,mouse_filter", GRC_HC_FORMATION="inline",
                GRC_STREAM_VERSION="24", GRC_ROOT_SIZE="presentation:1920x1080",
                GRC_LIVE_ALLOWED_ORIGINS=allowed, GRC_LIVE_AUTH="token",
                GRC_LIVE_LISTEN=f"127.0.0.1:{port}") as (hub, read_hub, drain_hub):
        try:
            read_hub(r"^MOVEMENT_READY")
            with contextlib.ExitStack() as stack:
                origin = ""
                if platform == "web":
                    client, read_client, drain_client = player(stack, folder, size)
                    origin = read_client(r"^MOVEMENT_ORIGIN (https://127.0.0.1:\d+)")[1]
                args = ["dotnet", assembly, "session-host", cert, key, str(port), evidence / "live-token", "1920", "1080"]
                host, read_host, drain_host = stack.enter_context(launch(
                    folder / "host.log", args, COUCHCOOP_CLIENT_ORIGIN=origin,
                    GRC_LIVE_ALLOWED_ORIGINS=allowed))
                address = "https://localhost:" + read_host(r"session ready (\d+)")[1]
                drain_host.start()
                if platform == "web":
                    send(client, address)
                else:
                    if prediction:
                        context = ssl.create_default_context(cafile=str(cert))
                        with urlopen(address + "/client/session/predictor.wasm", context=context, timeout=5) as response:
                            digest = sha256(response.read(524289)).hexdigest()
                        assert digest == os.environ["SESSION_PREDICTOR_DIGEST"], (folder, digest)
                        print(f"native {size} served predictor SHA-256 {digest} matches replay", flush=True)
                    client, read_client, drain_client = player(stack, folder, size, address)
                frame, instance, seq = read_hub(r"^MOVEMENT_PICTURE (\d+) (\d+) (\d+)").groups()
                assert seq == "1", seq
                drain_hub.start()
                send(host, f"picture {frame} {instance}")
                read_client(r"^MOVEMENT_OK")
                drain_client.start()
                status = client.wait()
                # A compositor can fail during teardown. Check the actual editor status.
                if platform == "native":
                    status = int((folder / "exit").read_text())
                assert status == 0, folder
                send(host, "stop")
                assert host.wait() == 0, folder
        finally:
            with contextlib.suppress(BrokenPipeError):
                send(hub, "resume")
    signal.alarm(0)
    assert (folder / "capture.log").read_text().count("MOVEMENT_PICTURE ") == 1
    check_host(folder)
    print(f"{platform} {size} frame={frame} receipts=1 drags=1 releases=1 packs=0", flush=True)


signal.signal(signal.SIGALRM, deadline)
for name in ("native", "web"):
    for resolution in ("1280x720", "2400x1080", "1080x2400"):
        run(name, resolution)
layer = "A" if prediction else "B"
print(f"Layer {layer} movement: 3 native, 3 web, 6 drags, 6 releases, 0 packs")
