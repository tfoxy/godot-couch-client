"""Compare receiver-clock gaps and measure shared capture costs."""
import argparse
from contextlib import ExitStack
from dataclasses import dataclass
from functools import partial
from itertools import pairwise
import json
import os
from pathlib import Path
import signal
import socket
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from session_helpers import launch, player, send

EVENTS = ("join", "leave", "return")
WINDOW = 3_000_000
LIMIT = 100_000
COUNTS = (1, 2, 4, 8, 8, 4, 2, 1)
COST_SECONDS = 5


def gaps(pictures, start):
    """Use receiver microseconds. Folded sequences share one application time."""
    middle, end = start + WINDOW, start + 2 * WINDOW
    calm = [t for t in pictures if start <= t < middle]
    event = [t for t in pictures if middle <= t < end]
    # A gap spanning the transition belongs to the event alone. Include the
    # unfinished interval at the end even if the next picture never arrives.
    if not calm or not event:
        raise ValueError(f"no new pictures (calm={len(calm)}, event={len(event)})")

    def longest(times):
        return max(b - a for a, b in pairwise(times))

    return longest([start, *calm]), longest([calm[-1], *event, end])


def applied(records):
    times = []
    for row in records:
        if row.get("stage") != "applied" or row["event"] != "ack" or row["ignored"]:
            continue
        t = row["receiver_t_us"]
        if times and t < times[-1]:
            raise RuntimeError("Receiver clock moved backwards")
        if not times or times[-1] != t:
            times.append(t)
    return times


def check_streams(folder, streams):
    selected = {}
    for line in (folder / "capture.log").read_text().splitlines():
        if line.startswith("SHARED_STREAM "):
            _, connection, stream = line.split()
            selected[stream] = int(connection)
    assert len(set(streams.values())) == len(streams), f"Duplicate stream ID: {streams}"
    assert set(selected) == set(streams.values()), f"Capture {selected} disagrees with clients {streams}"
    assert len(set(selected.values())) == len(streams), selected
    taps = set((folder / "hub").glob("live-*.jsonl"))
    assert len(taps) == len(streams), f"Unexpected capture connections: {taps}"
    logs = {}
    for role, stream in streams.items():
        connection = selected[stream]
        path = folder / "hub" / f"live-{connection}.jsonl"
        records = [json.loads(line) for line in path.read_text().splitlines()]
        assert records[0]["event"] == "open" and records[0]["stream_id"] == stream, path
        assert all(row["stream_id"] == stream for row in records if row.get("event") == "ack"), path
        assert applied(records), path
        logs[role] = records
        print(f"{role} stream={stream} connection={connection}", flush=True)
    return logs


def check_pairs(folder, staying, visitor, streams, marks):
    logs = check_streams(folder, streams)
    pictures = applied(logs[staying])
    if not marks:
        # Even without a timing comparison, require overlapping playback.
        for other in (visitor, visitor + "-return"):
            first = logs[other][0]["t_us"]
            last = logs[other][-1]["t_us"]
            assert any(row.get("stage") == "applied" and first <= row["t_us"] <= last
                       for row in logs[staying]), other
    for previous, following in ((visitor + "-warmup", staying), (visitor, visitor + "-return")):
        if previous in logs and following in logs:
            closed = [row for row in logs[previous] if row.get("event") == "close"]
            assert len(closed) == 1 and closed[0]["t_us"] <= logs[following][0]["t_us"], previous
    failed = []
    for event, (start, before, after) in marks.items():
        # The tap's open/close times and Python monotonic are Linux CLOCK_MONOTONIC.
        # Count transitions across all possible windows, but require the expected
        # one to fall inside the event window for every possible receiver mark.
        latest_middle = after + WINDOW
        earliest_end = before + 2 * WINDOW
        transitions = [(role, row["event"], row["t_us"]) for role, rows in logs.items() for row in rows
                       if row.get("event") in ("open", "close") and before <= row["t_us"] < after + 2 * WINDOW]
        expected = visitor + "-return" if event == "return" else visitor
        kind = "close" if event == "leave" else "open"
        if (len(transitions) != 1 or transitions[0][:2] != (expected, kind)
                or not latest_middle <= transitions[0][2] < earliest_end):
            raise RuntimeError(f"{event}: expected only {expected} {kind} in "
                               f"[{latest_middle}, {earliest_end}), got {transitions}")
        transition = transitions[0][2]
        elapsed = transition - latest_middle
        try:
            calm, changed = gaps(pictures, start)
            # A permanent stop at the transition must be able to exceed the limit.
            remaining = earliest_end - transition
            if remaining <= calm + LIMIT:
                raise RuntimeError(f"{event}: only {remaining} us guaranteed after {kind}, "
                                   f"need more than {calm + LIMIT} us")
            ok = changed <= calm + LIMIT
            result = f"calm={calm / 1000:.3f} ms event={changed / 1000:.3f} ms"
        except ValueError as error:
            ok = False
            result = str(error)
        print(f"{folder.name} {event} {kind} at {elapsed / 1000:.3f} ms {result} {'PASS' if ok else 'FAIL'}",
              flush=True)
        if not ok:
            failed.append(event)
    return failed


def wait_until(target):
    time.sleep(max(0, target - time.monotonic_ns() // 1000) / 1_000_000)


def exercise(folder, hub, clients, addresses, hosts, staying, visitor, events, inject):
    stay, read_stay, _ = clients[staying]
    other, read_other, _ = clients[visitor]
    streams = {}
    visit = 0

    def playing(key):
        nonlocal visit
        visit += 1
        streams[key] = read_other(r"^SHARED_PLAYING (\S+)$")[1]
        hosts[visitor][1](rf"session receipt {visit}$")

    def prepare_leave():
        if visitor == "web":
            send(other, "prepare-leave")
            read_other(r"^SHARED_READY$")

    def left():
        read_other(r"^SHARED_LEFT$")
        hosts[visitor][1](rf"session release {visit}$")

    def prepare_join():
        if visitor == "web":
            send(other, addresses["web"])
            read_other(r"^SHARED_READY$")

    # Keep first-use startup of the visitor and its relay outside both windows.
    # The capture must confirm this stream closed before the staying one opened.
    if events:
        send(other, "join")
        playing(visitor + "-warmup")
        prepare_leave()
        send(other, "leave")
        left()
        prepare_join()
    send(stay, "join")
    streams[staying] = read_stay(r"^SHARED_PLAYING (\S+)$")[1]
    hosts[staying][1](r"session receipt 1$")
    marks = {}
    for event in EVENTS:
        if event == "leave":
            prepare_leave()
        # A retry may need earlier transitions to restore the initial state.
        # Only the failed comparisons get another pair of windows.
        before = time.monotonic_ns() // 1000
        send(stay, "mark")
        receiver_start = int(read_stay(r"^SHARED_MARK (\d+)$")[1])
        after = time.monotonic_ns() // 1000
        if event in events:
            marks[event] = (receiver_start, before, after)
            (folder / "windows.json").write_text(json.dumps(marks))
            wait_until(after + WINDOW + 1_000_000)
        send(other, "leave" if event == "leave" else "join")
        if inject == "pause":
            hub.send_signal(signal.SIGSTOP)
            try:
                time.sleep(0.300)
            finally:
                hub.send_signal(signal.SIGCONT)
        elif inject == "stop":
            send(stay, "freeze")
            read_stay(r"^SHARED_FROZEN$")
        if event == "leave":
            left()
        else:
            playing(visitor if event == "join" else visitor + "-return")
        if event in marks:
            wait_until(after + 2 * WINDOW)
        if events and event == events[-1]:
            break
        if event == "leave":
            prepare_join()
    return streams, marks


def start_capture(stack, folder, out, rs, *, cost=False, joint=False, sound=False):
    evidence = folder / "hub"
    evidence.mkdir(parents=True, exist_ok=True)
    template = Path.home() / ".cache/godot-render-stream/templates/4.5.1-stable/linux_release.x86_64"
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    allowed = f"http://127.0.0.1:{port}"
    command = [template, "--headless", "--max-fps", "30", "--path", out / "scene"]
    if cost:
        command += ["--", "--cost"]
    options = {"GRC_LIVE_MAX_CONNECTIONS": "8" if cost else "4"}
    if joint:
        command += ["--", "--joint"]
        options.update(GRC_LIVE_MAX_CONNECTIONS="64", GRC_LIVE_MAX_TRACKS="64",
                       GRC_ITEM_META="instance_id,mouse_filter")
    if sound:
        options.update(GRC_LIVE_TRACKS="audio", GRC_AUDIO="sample",
                       GRC_AUDIO_ABI_TABLE=str(rs / "calibration/abi/godot-4.5.1-audio-driver.json"))
    hub, ready, drain = stack.enter_context(launch(
        folder / "capture.log", command,
        RS_FIXTURE_ARM="late" if sound else "born",
        GRC_EXTENSION=str(rs / "capture/build/render_stream_capture.gdextension"),
        GRC_CALIBRATION=str(rs / "calibration/godot-4.5.1-stable-linux-release.json"),
        GRC_MODE="standby", GRC_ADOPT="arm", GRC_EVIDENCE_DIR=str(evidence),
        GRC_UNKNOWN_ITEM="skip", GRC_TEXTURE_DECODE="engine", GRC_TEXTURE_WORKERS="2",
        GRC_HC_FORMATION="inline", GRC_STREAM_VERSION="24", GRC_ROOT_SIZE="presentation:1920x1080",
        GRC_LIVE_ALLOWED_ORIGINS=allowed, GRC_LIVE_AUTH="token", **options,
        GRC_LIVE_TAP_DIR=str(evidence), GRC_LIVE_LISTEN=f"127.0.0.1:{port}"))
    ready(r"^SHARED_READY$")
    if sound:
        audio = json.loads((evidence / "live-audio.json").read_text())
        assert audio["godot"]["state"] == "sample", audio["godot"]
    return hub, port, allowed, ready, drain


def capture(stack, folder, out, rs, *, cost=False):
    hub, port, allowed, _, drain = start_capture(stack, folder, out, rs, cost=cost)
    drain.start()
    return hub, port, allowed


def run(args, staying, attempt, events):
    editor, out, rs, assembly, dist = args.paths
    visitor = "web" if staying == "native" else "native"
    folder = out / f"{staying}-{attempt}"
    signal.alarm(90)
    evidence = folder / "hub"
    project = out / "project"
    cert, key = project / "test.crt", out / "key.pem"
    with ExitStack() as stack:
        hub, port, allowed = capture(stack, folder, out, rs)
        start = partial(player, stack, size="1280x720", editor=editor, out=out, dist=dist, fixture="shared")
        for name in ("web", "native"):
            (folder / name).mkdir()
        web = start(folder / "web")
        origin = web[1](r"^SHARED_ORIGIN (https://127.0.0.1:\d+)$")[1]
        addresses = {}
        hosts = {}
        for name in ("web", "native"):
            host, read, drain = stack.enter_context(launch(
                folder / name / "host.log",
                ["dotnet", assembly, "session-host", cert, key, str(port), evidence / "live-token", "1920", "1080"],
                COUCHCOOP_CLIENT_ORIGIN=origin if name == "web" else "",
                COUCHCOOP_SESSION_HOST_BIND="127.0.0.1", GRC_LIVE_ALLOWED_ORIGINS=allowed))
            addresses[name] = "https://localhost:" + read(r"session ready (\d+)")[1]
            hosts[name] = host, read, drain
        native = start(folder / "native", address=addresses["native"])
        send(web[0], addresses["web"])
        clients = {"native": native, "web": web}
        for _, read, _ in clients.values():
            read(r"^SHARED_READY$")
        streams, marks = exercise(folder, hub, clients, addresses, hosts, staying, visitor, events, args.inject)
        for child, _, drain in clients.values():
            drain.start()
            send(child, "stop")
        for name, (child, _, _) in clients.items():
            status = child.wait()
            if name == "native":
                status = int((folder / name / "exit").read_text())
            assert status == 0, name
        for host, _, drain in hosts.values():
            drain.start()
            send(host, "stop")
            assert host.wait() == 0
    signal.alarm(0)
    return check_pairs(folder, staying, visitor, streams, marks)


@dataclass
class Cost:
    count: int
    pictures: int
    cpu_us_per_picture: float
    rss_mib: float
    total_bytes: int


def sample_window(hub, timeline, folder, count):
    # Read the capture's flushed 1 Hz records through a FIFO. Each record triggers
    # a CPU sample, so setup, initial messages and shutdown stay outside the deltas.
    samples = []
    ticks_per_second = os.sysconf("SC_CLK_TCK")
    stat = Path(f"/proc/{hub.pid}/stat")
    with (folder / "samples.jsonl").open("w") as log:
        for line in timeline:
            # Fields 14 and 15 after removing pid and the parenthesized command.
            fields = stat.read_text().rsplit(")", 1)[1].split()
            row = json.loads(line)
            row["cpu_ticks"] = int(fields[11]) + int(fields[12])
            row["ticks_per_second"] = ticks_per_second
            print(json.dumps(row), file=log, flush=True)
            clients = row["connections"]
            if not samples and (len(clients) < count or not all(c["acks"][1] for c in clients)):
                continue
            assert len(clients) == count, folder
            samples.append(row)
            if len(samples) == COST_SECONDS + 1:
                return samples
    raise RuntimeError(f"Incomplete capture timeline in {folder}")


def measure(samples, logs):
    start, end = samples[0], samples[-1]
    assert round((end["t_us"] - start["t_us"]) / 1_000_000) == COST_SECONDS, "Missing timeline tick"
    before = {c["connection"]: c for c in start["connections"]}
    after = {c["connection"]: c for c in end["connections"]}
    assert before.keys() == after.keys() == {rows[0]["connection"] for rows in logs.values()}
    # A picture published to multiple streams counts once, even if some streams
    # coalesced updates. Tap sizes are uncoded, so take wire bytes from the hub.
    frames = set()
    for rows in logs.values():
        sent = [r["frame"] for r in rows if r.get("sent") and start["frame"] < r["frame"] <= end["frame"]]
        key = rows[0]["connection"]
        assert sent and len(sent) == after[key]["sent"] - before[key]["sent"], key
        assert after[key]["acks"][1] > before[key]["acks"][1], key
        frames.update(sent)
    cpu_us = (end["cpu_ticks"] - start["cpu_ticks"]) * 1_000_000 / start["ticks_per_second"]
    rss = sum(row["rss_bytes"] for row in samples) / len(samples)
    total = sum(after[k]["bytes_sent"] - before[k]["bytes_sent"] for k in before)
    return Cost(len(logs), len(frames), cpu_us / len(frames), rss / 2**20, total)


def cost_run(out, rs, index, count):
    # A fresh process per count keeps high-water allocations out of the descending pass.
    folder = out / f"cost-{index}-{count}"
    print(f"{folder.name} measuring {count} null receivers", flush=True)
    evidence = folder / "hub"
    evidence.mkdir(parents=True)
    signal.alarm(45)
    with ExitStack() as stack:
        fifo = evidence / "perf-timeline.jsonl"
        os.mkfifo(fifo)
        stack.callback(fifo.unlink)
        timeline = stack.enter_context(os.fdopen(os.open(fifo, os.O_RDWR), "r"))
        hub, port, _ = capture(stack, folder, out, rs, cost=True)
        receivers = {}
        for i in range(count):
            name = f"null-{i + 1}"
            command = [rs.parent / "node_modules/.bin/tsx", "--conditions=development",
                       rs / "scripts/lib/null-receiver.ts", "--url", f"ws://127.0.0.1:{port}/render-stream",
                       "--token-file", evidence / "live-token", "--out", folder / name]
            child, _, drain = stack.enter_context(launch(folder / f"{name}.log", command))
            drain.start()
            receivers[name] = child
        samples = sample_window(hub, timeline, folder, count)
        send(hub, "stop")
        assert hub.wait() == 0, folder
        streams = {}
        for name, child in receivers.items():
            assert child.wait() == 0, folder / f"{name}.log"
            report = json.loads((folder / name / "null-receiver.json").read_text())
            assert report["end"] and report["transactions"] and report["stream_id"], name
            streams[name] = report["stream_id"]
    signal.alarm(0)
    return measure(samples, check_streams(folder, streams))


def costs(args):
    _, out, rs, _, _ = args.paths
    rows = [cost_run(out, rs, i, n) for i, n in enumerate(COUNTS, 1)]
    print("Capture cost over 5 s. Deltas per added receiver compare with half the count in the same pass.")
    print("pass   n  pictures  CPU us/pic  mean RSS MiB  B/receiver   +us/pic     +MiB       +B")
    for label, group in (("up", rows[:4]), ("down", rows[4:])):
        by_count = {r.count: r for r in group}
        for row in group:
            base = by_count.get(row.count // 2)
            delta = "         -        -        -"
            if base:
                added = row.count - base.count
                delta = (f"{(row.cpu_us_per_picture - base.cpu_us_per_picture) / added:10.2f}"
                         f"{(row.rss_mib - base.rss_mib) / added:9.3f}"
                         f"{(row.total_bytes - base.total_bytes) / added:9.1f}")
            print(f"{label:4} {row.count:3} {row.pictures:9} {row.cpu_us_per_picture:11.2f} "
                  f"{row.rss_mib:13.3f} {row.total_bytes / row.count:11.1f} {delta}")


def main(args):
    recovered = []
    events = EVENTS
    roles = ("native", "web")
    if args.inject:
        roles = ("native",)
        events = ("join",)
    elif args.connections_only:
        events = ()
        print("Connections only. No gap measurements.", flush=True)
    for staying in roles:
        failed = run(args, staying, 1, events)
        if failed:
            repeated = run(args, staying, 2, failed)
            recovered.extend(f"{staying} {event}" for event in failed if event not in repeated)
            if repeated:
                sys.exit(f"{staying}: gap check failed twice for {', '.join(repeated)}" + retry_summary(recovered))
    if not args.connections_only and not args.inject:
        costs(args)
    print("Shared capture PASS" + retry_summary(recovered))


def retry_summary(recovered):
    return " (passed on repeat: " + ", ".join(recovered) + ")" if recovered else ""


def deadline(*_):
    raise TimeoutError("Shared capture fixture exceeded its deadline")


if __name__ == "__main__":
    for name in list(os.environ):
        if name.startswith(("GRC_", "RS_")) or name in ("DISPLAY", "WAYLAND_DISPLAY"):
            del os.environ[name]
    signal.signal(signal.SIGALRM, deadline)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs=5, type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--connections-only", action="store_true", help="Check both roles without timing")
    mode.add_argument("--inject", choices=("pause", "stop"),
                      help="Exercise the failure path twice during the native receiver's join pair")
    args = parser.parse_args()
    main(args)
