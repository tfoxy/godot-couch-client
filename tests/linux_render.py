"""Check the packaged application's fullscreen window and capture gamescope output."""
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys

from session_fixture import free_port, hub, process, read_until, timed_out

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/lib"))
from session_http import native_http

image, scratch, out, rs, fixture = map(Path, sys.argv[1:])
display = json.loads((scratch / "display/gamescope.json").read_text())
if display["backend"] != "headless" or "DISPLAY" in os.environ or "WAYLAND_DISPLAY" in os.environ:
    raise RuntimeError("Expected a private headless compositor")
log = (scratch / "display/gamescope.log").read_text()
socket = re.search(r"Running compositor on wayland display '([^']+)'", log)[1]
private = {"DISPLAY": display["display"], "XDG_SESSION_TYPE": "x11", "WAYLAND_SOCKET": "-1"}
signal.signal(signal.SIGALRM, timed_out)
for name in list(os.environ):
    if name.startswith(("GRC_", "RS_", "SESSION_HOST_WT_")) or name in (
            "COUCHCOOP_SESSION_WEBTRANSPORT", "COUCHCLIENT_WEBTRANSPORT"):
        del os.environ[name]


def command(*args):
    return subprocess.check_output(args, env=dict(os.environ, **private), text=True, timeout=10).strip()


def capture(name):
    path = out / f"{name}.png"
    # The compositor writes the image asynchronously. Subscribe before asking for it.
    with process(["inotifywait", "-m", "-e", "close_write,moved_to", "--format", "%f", out],
                 LC_ALL="C") as watcher, (scratch / "capture.log").open("a") as events:
        read_until(watcher, events, "Watches established")
        subprocess.run(["gamescopectl", "screenshot", path], check=True, timeout=10,
                       env=dict(os.environ, GAMESCOPE_WAYLAND_DISPLAY=socket))
        read_until(watcher, events, "^" + re.escape(path.name) + "$")
    width, height, colors = command("identify", "-format", "%w %h %k", path).split()
    if (width, height) != ("1280", "800") or int(colors) < 16:
        raise RuntimeError(f"Unexpected screenshot {path}: {width}x{height}, {colors} colors")
    print(f"Captured {path}", flush=True)


def render(renderer, host=None, host_log=None):
    signal.alarm(45)
    env = dict(private, TMPDIR=str(scratch), XDG_DATA_HOME=str(scratch / renderer))
    if renderer == "opengl":
        env.update(VK_DRIVER_FILES="/dev/null", VK_ICD_FILENAMES="/dev/null")
    args = ["stdbuf", "-oL", image, "--appimage-extract-and-run", "--audio-driver", "Dummy",
            "--max-fps", "30", "--quit-after", "360" if host else "210", "--print-fps"]
    with process(args, **env) as app, (out / f"{renderer}.log").open("w") as stream:
        # Wait for the engine to have presented frames before reading the window.
        read_until(app, stream, "Project FPS:")
        window = command("xdotool", "search", "--onlyvisible", "--name", "^Godot Couch$")
        props = command("xprop", "-id", window, "WM_CLASS", "_NET_WM_STATE", "_MOTIF_WM_HINTS")
        geometry = command("xwininfo", "-id", window)
        stream.write(props + "\n" + geometry + "\n")
        # Gamescope leaves _NET_WM_STATE empty even for fullscreen clients.
        # Check the mapped window against the entire compositor surface.
        if ('"io.github.tfoxy.godotcouch"' not in props
                or "Border width: 0" not in geometry or "1280x800+0+0" not in geometry):
            raise RuntimeError(f"Unexpected window in {stream.name}")
        capture(f"hosts-{renderer}")
        if host:
            command("xdotool", "key", "Return")
            read_until(host, host_log, r"^session receipt 1$")
            read_until(app, stream, r"^\[receiver\] seq \d+ applied")
            read_until(app, stream, "Project FPS:")
            capture("joined")
        stream.write(app.stdout.read())
        if app.wait():
            raise RuntimeError(f"Failed run in {stream.name}")
    text = (out / f"{renderer}.log").read_text()
    expected = r"Vulkan .*Forward\+" if renderer == "vulkan" else r"OpenGL .*Compatibility"
    if renderer == "opengl" and "switching to OpenGL" not in text:
        raise RuntimeError(f"Missing Vulkan fallback in {stream.name}")
    if not re.search(expected, text) or "SCRIPT ERROR:" in text:
        raise RuntimeError(f"Check renderer in {stream.name}")
    print(f"PASS {renderer} fullscreen and window class")
    signal.alarm(15 if host else 0)


def with_host():
    required = [fixture, rs / "capture/build/render_stream_capture.gdextension",
                rs / "capture/build/librender_stream_capture.so", rs / "capture/build/librender_stream_net.so",
                rs / "fixtures/capture-scale/project.godot", rs / "calibration/godot-4.5.1-stable-linux-release.json",
                Path.home() / ".cache/godot-render-stream/templates/4.5.1-stable/linux_release.x86_64"]
    missing = [str(item) for item in required if not item.is_file()]
    if missing:
        print("SKIP join, missing " + ", ".join(missing))
        render("vulkan")
        return
    cert, key = scratch / "test.crt", scratch / "test.key"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                    "-keyout", key, "-out", cert], stderr=subprocess.PIPE, check=True)
    port, tcp, udp = free_port()
    tcp.close()
    udp.close()
    with hub(rs, port, scratch) as evidence, (out / "host.log").open("w") as log:
        args = ["dotnet", fixture, "session-host", cert, key, str(port), evidence / "live-token", "1920", "1080"]
        with process(args) as host:
            listener = int(read_until(host, log, r"session ready (\d+)")[1])
            host.stdin.write("picture 1 1\n")
            host.stdin.flush()
            with native_http(listener, profile=False) as address:
                data = scratch / "vulkan/Godot Couch"
                data.mkdir(parents=True)
                (data / "settings.json").write_text(json.dumps({"session_name": "Alex", "auto_join": True}))
                # The first saved host has focus when the Hosts screen opens.
                (data / "session-hosts.json").write_text(json.dumps([
                    {"name": "Stream fixture", "origin": address, "last_used_unix": 1}]))
                render("vulkan", host, log)
            host.stdin.write("stop\n")
            host.stdin.flush()
            log.write(host.stdout.read())
            if host.wait():
                raise RuntimeError("Standalone host failed")
    transcript = (out / "host.log").read_text().splitlines()
    if "session release 1" not in transcript or "session pack requests 0" not in transcript:
        raise RuntimeError("Expected a released live view with no pack requests")
    print("PASS standalone host join and relay")


with_host()
render("opengl")
