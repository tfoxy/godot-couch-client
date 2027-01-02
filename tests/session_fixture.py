"""Standalone session host and capture process helpers for native tests."""
import contextlib
import os
from pathlib import Path
import re
import signal
import socket
import subprocess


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


def host_stopped(transcript):
    return re.search(r"^session (?:stopped|pack requests \d+)$", transcript, re.M) is not None


def timed_out(*_):
    raise TimeoutError("Native session fixture exceeded its deadline")


@contextlib.contextmanager
def hub(rs, port, directory, **env):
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
