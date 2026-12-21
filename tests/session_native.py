"""Use the standalone host's absent pack root and real relay. Never launch on a desktop."""
import contextlib
import os
from pathlib import Path
import re
import resource
import signal
import socket
import subprocess
import sys

resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
for name in list(os.environ):
    if name.startswith(("GRC_", "RS_")) or name in ("DISPLAY", "WAYLAND_DISPLAY"):
        del os.environ[name]

editor, directory, stream, fixture = sys.argv[1:]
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


def run(size, late, port, evidence):
    logdir = out / size
    logdir.mkdir()
    width, height = size.split("x")
    args = ["dotnet", fixture, "session-host", cert, key, str(port), evidence / "live-token", "1920", "1080"]
    if late:
        args.append("late")
    with process(args) as host, (logdir / "host.log").open("w") as log:
        address = "https://localhost:" + read_until(host, log, r"session ready (\d+)")[1]
        command = ["gamescope", "--backend", "headless", "-W", width, "-H", height, "-w", width, "-h", height,
                   "--", "sh", "-c", 'status=$1; shift; "$@"; echo $? > "$status"', "fixture", logdir / "exit",
                   editor, "--display-driver", "x11", "--path", project, "--max-fps", "30", "--resolution", size,
                   "--script", "res://session_native_test.gd", "--", address, logdir]
        with process(command, XDG_SESSION_TYPE="x11", XDG_DATA_HOME=str(logdir / "data")) as client, \
                (logdir / "client.log").open("w") as rendered:
            passed = 0
            for line in client.stdout:
                rendered.write(line)
                rendered.flush()
                if line.startswith(("SCRIPT ERROR:", "ERROR:", "FAIL ")):
                    raise RuntimeError(f"{line.strip()} in {rendered.name}")
                if line.startswith("fixture "):
                    action = line.split()[1]
                    if action == "submitted":
                        if not late:
                            continue
                        action = "attempt"
                    host.stdin.write(action + "\n")
                    host.stdin.flush()
                if line.startswith("Native session passed "):
                    passed = int(line.split()[-1])
            # Some gamescope versions crash in shutdown after the child exits.
            # Read the actual editor status independently of the compositor.
            client.wait()
            if not passed or (logdir / "exit").read_text().strip() != "0":
                raise RuntimeError(f"Native checks failed in {rendered.name}")
        host.stdin.write("stop\n")
        host.stdin.flush()
        log.write(host.stdout.read())
        if host.wait():
            raise RuntimeError(f"Host failed in {log.name}")
    transcript = (logdir / "host.log").read_text()
    receipts = re.findall(r"session receipt (\d+)", transcript)
    if "session pack requests 0" not in transcript:
        raise RuntimeError(f"Expected zero pack requests in {log.name}")
    if receipts != ["1", "2", "3", "4"] or "session release 4" not in transcript:
        raise RuntimeError(f"Expected one receipt and release per generation in {log.name}: {transcript}")
    print(f"{size} late={late} checks={passed} receipts={len(receipts)} packs=0", flush=True)


signal.signal(signal.SIGALRM, timed_out)
with socket.socket() as reservation:
    reservation.bind(("127.0.0.1", 0))
    port = reservation.getsockname()[1]
evidence = out / "evidence"
evidence.mkdir()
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
                 GRC_LIVE_LISTEN=f"127.0.0.1:{port}") as hub, (out / "hub.log").open("w") as log:
        read_until(hub, log, r"live: listening")
        for size in ("1280x720", "2400x1080", "1080x2400"):
            signal.alarm(75)
            run(size, size == "2400x1080", port, evidence)
finally:
    signal.alarm(0)
    (evidence / "resources.jsonl").unlink(missing_ok=True)
    key.unlink(missing_ok=True)
    (evidence / "live-token").unlink(missing_ok=True)
