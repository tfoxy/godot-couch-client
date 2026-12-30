"""Exercise installed clients sharing one screen through one real relay."""
import argparse
from contextlib import ExitStack, contextmanager
from functools import partial
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from session_helpers import launch, player, send
from session_shared import LIMIT, WINDOW, applied, check_streams, gaps, start_capture, wait_until

PAIRS = (("native", "web"), ("web", "web"), ("native", "native"))


def start_host(stack, folder, out, assembly, view, origin, port, allowed, sound):
    hub = folder / "hub"
    live = hub / "live-token"
    args = ["dotnet", assembly, "session-host", out / "project/test.crt", out / "key.pem"]
    env = dict(COUCHCOOP_CLIENT_ORIGIN=origin, GRC_LIVE_ALLOWED_ORIGINS=allowed)
    if view == "host":
        args += [str(port), live, "1920", "1080", "shared"]
    else:
        # Leave the host's own view unserved. Only the selected seat leads to the capture.
        unused = stack.enter_context(socket.socket())
        unused.bind(("127.0.0.1", 0))
        (hub / "host.token").write_text(secrets.token_hex(32))
        audio = hub / "live-track-audio-token" if sound else hub / "audio.token"
        if not sound:
            audio.write_text(secrets.token_hex(32))
        args += [str(unused.getsockname()[1]), hub / "host.token", "1920", "1080",
                 "seat", "Alex", str(port), live, audio]
        # The seat's named pipe must fit in a 103-byte Unix socket path.
        env["TMPDIR"] = stack.enter_context(tempfile.TemporaryDirectory(
            prefix="joint-", dir=os.environ.get("XDG_RUNTIME_DIR") or "/tmp"))
    host, read, drain = stack.enter_context(launch(folder / "host.log", args, **env))
    address = "https://localhost:" + read(r"^session ready (\d+)$")[1]
    return host, read, drain, address


def check_receipts(folder, streams, layers):
    trace = (folder / "host.log").read_text()
    counts = re.findall(r"^session receipt (\d+)$", trace, re.M)
    assert list(map(int, counts)) == list(range(1, len(streams) + 1)), counts
    expected = [stream for role, stream in streams.items() if layers[role] != "C"]
    receipts = re.findall(r"^session picture receipt (\S+)$", trace, re.M)
    bindings = re.findall(r"^session bound (\S+) (\S+)$", trace, re.M)
    assert receipts == expected, (receipts, expected)
    assert [stream for _, stream in bindings] == expected, bindings
    assert len(set(device for device, _ in bindings)) == len(bindings), bindings


def inputs(folder):
    trace = (folder / "host.log").read_text()
    return [(device, json.loads(payload))
            for device, payload in re.findall(r"^session input (\S+) (.+)$", trace, re.M)]


def check_taps(game, taps):
    edges = [(device, action) for device, action in inputs(game.folder) if action["kind"] == "MouseClick"]
    assert len(edges) == 2 * len(taps), edges
    devices = set()
    for i, (role, (x, y)) in enumerate(taps.items()):
        device = edges[2 * i][0]
        assert device not in devices, (role, device)
        devices.add(device)
        if role in game.devices:
            assert device == game.devices[role], (role, device, game.devices)
        for (source, action), pressed in zip(edges[2 * i:2 * i + 2], (True, False)):
            assert source == device and action["control"] == "left" and action["pressed"] is pressed, edges
            # A 1280x720 viewport covers a 1920x1080 presentation.
            assert abs(action["x"] - x * 1.5) <= 1 and abs(action["y"] - y * 1.5) <= 1, edges


class Session:
    def __init__(self, stack, paths, name, view, pair, sound):
        editor, out, rs, assembly, dist = paths
        self.folder = folder = out / name
        print(f"Running {name}", flush=True)
        _, port, allowed, self.read_hub, self.drain_hub = start_capture(
            stack, folder, out, rs, joint=True, sound=sound)
        start = partial(player, stack, size="1280x720", editor=editor, out=out, dist=dist, fixture="joint")
        self.platforms = {f"{i}-{kind}": kind for i, kind in enumerate(pair)}
        self.clients = {}
        self.streams = {}
        self.layers = {}
        self.devices = {}
        origin = ""
        for role, platform in self.platforms.items():
            (folder / role).mkdir()
            if platform == "web":
                self.clients[role] = start(folder / role)
                child, read, _ = self.clients[role]
                send(child, origin or "serve")
                if not origin:
                    origin = read(r"^JOINT_ORIGIN (https://127.0.0.1:\d+)$")[1]
        self.host, self.read_host, self.drain_host, self.address = start_host(
            stack, folder, out, assembly, view, origin, port, allowed, sound)
        for role, platform in self.platforms.items():
            if platform == "native":
                self.clients[role] = start(folder / role, address=self.address)
        for _, read, _ in self.clients.values():
            read(r"^(?:JOINT|SHARED)_READY$")

    def command(self, role, command, pattern=None):
        child, read, _ = self.clients[role]
        send(child, command)
        if pattern:
            return read(pattern)

    def join(self, role, layer, option=""):
        self.command(role, f"join {layer} {self.address} {option}".rstrip())
        self.playing(role, layer, role)

    def playing(self, role, layer, key):
        # Match each first picture to exactly one new connection.
        stream = self.clients[role][1](rf"^JOINT_PLAYING {layer} (\S+)$")[1]
        frame, instance, selected = self.read_hub(r"^JOINT_PICTURE (\d+) (\d+) (\S+)$").groups()
        assert stream == selected, (role, stream, selected)
        send(self.host, f"picture {frame} {instance} {selected}")
        self.streams[key] = stream
        self.layers[key] = layer
        count = int(self.read_host(r"^session receipt (\d+)$")[1])
        assert count == len(self.streams), (role, count, self.streams)
        if layer != "C":
            device, bound = self.read_host(r"^session bound (\S+) (\S+)$").groups()
            assert bound == stream, (role, bound, stream)
            self.devices[key] = device

    def leave(self, role):
        send(self.host, f"left {self.streams[role]}")
        self.command(role, "leave", r"^SHARED_LEFT$")
        self.read_host(r"^session release 1$")

    def tap(self, role, x, y):
        self.command(role, f"tap {x} {y}")
        self.read_host(r'^session input \S+ .*"kind":"MouseClick".*"pressed":false')

    def stop(self):
        self.drain_hub.start()
        for child, _, drain in self.clients.values():
            drain.start()
            send(child, "stop")
        for role, (child, _, _) in self.clients.items():
            status = child.wait()
            if self.platforms[role] == "native":
                status = int((self.folder / role / "exit").read_text())
            assert status == 0, role
        self.drain_host.start()
        send(self.host, "stop")
        assert self.host.wait() == 0, self.folder


@contextmanager
def session(paths, name, pair, view="seat", *, sound=False):
    signal.alarm(90)
    with ExitStack() as stack:
        game = Session(stack, paths, name, view, pair, sound)
        yield game
        game.stop()
    signal.alarm(0)
    game.logs = check_streams(game.folder, game.streams)
    check_receipts(game.folder, game.streams, game.layers)


def check_overlap(logs):
    # Receiver clocks are independent. Check overlap on the capture's clock.
    intervals = []
    for records in logs.values():
        assert len(applied(records)) > 1, "Only a retained picture"
        times = [row["t_us"] for row in records if row.get("stage") == "applied" and not row["ignored"]]
        intervals.append((times[0], times[-1]))
    assert max(a for a, _ in intervals) < min(b for _, b in intervals), intervals


def run(paths, view, pair, levels):
    name = "-".join([view, *pair, levels])
    with session(paths, name, pair, view) as game:
        for role, layer in zip(game.platforms, levels, strict=True):
            game.join(role, layer)
        taps = {}
        # Distinct points outside the profile control identify even unnamed C taps.
        for i, role in enumerate(game.platforms):
            x, y = 320 + (i % 2) * 640, (360, 220, 500)[i // 2]
            taps[role] = x, y
            game.tap(role, x, y)
    check_overlap(game.logs)
    check_taps(game, taps)
    print(f"{name} PASS streams={len(pair)} taps={len(taps)} named={sum(x != 'C' for x in levels)}", flush=True)


def drag(paths, owner_leaves, *, inject_release=False):
    name = "drag-owner" if owner_leaves else "drag-other"
    with session(paths, name, ("native", "web")) as game:
        a, b = game.platforms
        for role in (a, b):
            game.join(role, "B")
        owner = a if owner_leaves else b
        device = game.devices[owner]

        def gesture(command, x, kind):
            game.command(owner, f"{command} {x} 360")
            game.read_host(rf'^session input {device} .*"kind":"{kind}"')

        gesture("down", 240, "MouseClick")
        gesture("move", 320, "HoverElement")
        if not owner_leaves:
            game.leave(a)
            gesture("move", 400, "HoverElement")

        # Keep the finger down long enough for a delayed release to reach the
        # host, then mark its trace before we end the drag ourselves.
        time.sleep(0.5)
        send(game.host, "requests")
        game.read_host(r"^session requests ")
        if owner_leaves:
            game.leave(a)
        else:
            gesture("up", 400, "MouseClick")
    check_overlap(game.logs)
    check_drag(game.folder, device, owner_leaves, inject_release=inject_release)


def check_drag(folder, device, owner_leaves, *, inject_release=False):
    trace = (folder / "host.log").read_text()
    if inject_release:
        # Simulate the idle device cancelling the other device's drag at departure.
        # Keep the original host log intact.
        trace = trace.replace("session release 1\n", "session release-all\nsession release 1\n", 1)
    actions = inputs(folder)
    assert all(source == device for source, _ in actions), actions
    # A leaving shell can balance the press itself. Otherwise the host must
    # release it once. In both cases the other device must still be present.
    cancelled = trace.splitlines().count("session release-all")
    if cancelled > int(owner_leaves):
        raise SystemExit(f"{folder.name} FAIL release-all={cancelled} allowed={int(owner_leaves)}")
    expected = [("MouseClick", True, 360), ("HoverElement", None, 480)]
    if not owner_leaves:
        expected.append(("HoverElement", None, 600))
    if not cancelled:
        expected.append(("MouseClick", False, expected[-1][2]))
    assert len(actions) == len(expected), actions
    for (_, action), (kind, pressed, x) in zip(actions, expected, strict=True):
        assert action["kind"] == kind and action["pressed"] is pressed, actions
        assert kind != "MouseClick" or action["control"] == "left", actions
        assert abs(action["x"] - x) <= 1 and abs(action["y"] - 540) <= 1, actions
    moves = 1 if owner_leaves else 2
    markers = re.split(r"^session requests .*$", trace, flags=re.M)
    assert len(markers) == 2, (folder, "expected one requests marker", len(markers) - 1)
    before, after = markers
    assert before.count('"HoverElement"') == moves, (folder, "marker before last move")
    assert '"pressed":false' not in before and "session release-all" not in before, (folder, "early release")
    release = "session release-all" if cancelled else '"pressed":false'
    assert release in after, (folder, "missing release after marker")
    first, rest = trace.split("session release 1\n", 1)
    if owner_leaves:
        assert first.index('"HoverElement"') < first.index(release), actions
    else:
        assert '"HoverElement"' in first and rest.index('"HoverElement"') < rest.index('"pressed":false'), actions
    print(f"{folder.name} PASS moves={moves} released=1 cancellations={cancelled}", flush=True)


def rate(game, role, shown, stored, *, change=False):
    command = "set-rate" if change else "rate"
    reply = game.command(role, f"{command} {shown}", r"^JOINT_RATE (\S+) (\S+) (\S+)$")
    assert tuple(map(float, reply.groups())) == (shown, shown, stored), (role, reply[0], shown, stored)


def settings(paths):
    with session(paths, "settings", ("native", "native")) as game:
        first, second = game.platforms
        game.join(first, "B")
        rate(game, first, 30, 30, change=True)
        game.join(second, "B", "stored")
        rate(game, second, 30, 45)
        rate(game, first, 30, 30)
        rate(game, first, 36, 36, change=True)
        rate(game, second, 36, 45)
    check_overlap(game.logs)
    print("settings PASS shared=30,36 stored=36,45", flush=True)


def sound(paths):
    with session(paths, "sound", ("native", "native"), sound=True) as game:
        a, b = game.platforms
        for role in (a, b):
            game.join(role, "C", "sound")

        def measure(stage, *listeners):
            for role in listeners:
                game.command(role, "measure")
            for role in listeners:
                tone = game.clients[role][1](r"^JOINT_TONE (\S+) (\S+) (\d+)$")
                median, peak, frames = tone.groups()
                print(f"{stage} {role} tone={median} peak={peak} frames={frames}", flush=True)
                if role == a and stage == "muted":
                    assert float(peak) < 0.001, tone[0]
                else:
                    assert float(median) > 0.01, tone[0]

        measure("together", a, b)
        game.command(a, "mute", r"^JOINT_MUTED$")
        measure("muted", a, b)
        game.leave(a)
        measure("left", b)
    check_overlap(game.logs)
    print("sound PASS both playing, one muted, remaining listener playing after leave", flush=True)


def reconnect(paths, attempt, *, freeze=False):
    with session(paths, f"reconnect-{attempt}", ("native", "native")) as game:
        a, b = game.platforms
        for role in (a, b):
            game.join(role, "B")
        game.tap(a, 320, 360)
        before = time.monotonic_ns() // 1000
        start = int(game.command(b, "mark", r"^SHARED_MARK (\d+)$")[1])
        after = time.monotonic_ns() // 1000
        (game.folder / "window.json").write_text(json.dumps([start, before, after]))
        wait_until(after + WINDOW)
        send(game.host, f"left {game.streams[a]}")
        game.command(a, "disconnect")
        if freeze:
            game.command(b, "freeze", r"^SHARED_FROZEN$")
        game.read_host(r"^session release 1$")
        game.playing(a, "B", "return")
        game.tap(a, 960, 360)
        wait_until(after + 2 * WINDOW)
    check_taps(game, {a: (320, 360), "return": (960, 360)})
    return check_gap(game.logs, a, b, start, before, after, attempt)


def check_gap(logs, a, b, start, before, after, attempt):
    # Bound the mark on the receiver clock by two reads on the capture clock.
    # Both the lost connection and its replacement must fit the second window.
    close, = [row["t_us"] for row in logs[a] if row.get("event") == "close"]
    opened = logs["return"][0]["t_us"]
    end = before + 2 * WINDOW
    assert after + WINDOW <= close <= opened < end, (after + WINDOW, close, opened, end)
    try:
        calm, event = gaps(applied(logs[b]), start)
        assert end - opened > calm + LIMIT, "Not enough time to detect a stop on return"
        passed = event <= calm + LIMIT
        result = f"calm={calm / 1000:.3f} ms event={event / 1000:.3f} ms"
    except ValueError as error:
        passed = False
        result = str(error)
    print(f"reconnect-{attempt} {result} {'PASS' if passed else 'FAIL'}", flush=True)
    return passed


def deadline(*_):
    raise TimeoutError("Joint session exceeded its deadline")


if __name__ == "__main__":
    for key in list(os.environ):
        if key.startswith(("GRC_", "RS_", "SESSION_HOST_WT_")):
            del os.environ[key]
    signal.signal(signal.SIGALRM, deadline)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs=5, type=Path)
    parser.add_argument("part", choices=("pairs", "events", "six", "layers"))
    parser.add_argument("--inject", choices=("stop", "release"))
    args = parser.parse_args()
    if args.part == "pairs":
        for pair in PAIRS:
            for view in ("host", "seat"):
                run(args.paths, view, pair, "CC")
    elif args.part == "layers":
        for levels in ("BC", "AB"):
            run(args.paths, "seat", ("native", "web"), levels)
    elif args.part == "six":
        run(args.paths, "seat", ("native", "web") * 3, "CCCCCC")
    elif args.inject == "release":
        drag(args.paths, False, inject_release=True)
    else:
        if not args.inject:
            drag(args.paths, True)
            drag(args.paths, False)
            settings(args.paths)
            sound(args.paths)
        for attempt in (1, 2):
            if reconnect(args.paths, attempt, freeze=args.inject == "stop"):
                break
        else:
            raise SystemExit("Picture gap exceeded the allowance twice")
