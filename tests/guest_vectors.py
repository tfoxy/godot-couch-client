"""Regenerate the little-endian predictor fixtures without a Wasm toolchain."""
import json
from pathlib import Path
from struct import pack

OUT = Path(__file__).resolve().parents[1] / "docs/vectors/session"


def vector(method, args, expected):
    return [dict(target="free", method="guest_" + method, input=args, expected=expected)]


def write(name, vectors):
    (OUT / (name + ".json")).write_text(json.dumps(vectors, indent=2) + "\n")


def leb(n):
    return bytes([n]) if n < 128 else bytes([128 | (n & 127)]) + leb(n >> 7)


def sized(data):
    return leb(len(data)) + data


def section(kind, data):
    return bytes([kind]) + sized(data)


# step copies six identity words to the output, clears count and redraw,
# then returns 32. This doesn't depend on zero-initialized guest memory.
STEP = bytes.fromhex("41808002 4100 4118 fc0a0000 41808002 4200 370318 4120")


def module(*, code=STEP, pages=b"\x01\x01\x01", imported=False, start=False, table=False,
           data=None, param=0x7f, extra=False, name=b"step"):
    buf = b"\x00asm\x01\0\0\0"
    buf += section(1, bytes([2, 0x60, 1, param, 1, 0x7f, 0x60, 0, 0]))
    if imported:
        buf += section(2, b"\x01\x01x\x01y\x00\x01")
    buf += section(3, b"\x02\x00\x01")
    if table:
        buf += section(4, b"\x01\x70\x00\x01")
    buf += section(5, b"\x01" + pages)
    exports = sized(b"memory") + b"\x02\x00" + sized(name) + bytes([0, int(imported)])
    if extra:
        exports += sized(b"extra") + b"\x00\x01"
    buf += section(7, bytes([2 + extra]) + exports)
    if start:
        buf += section(8, b"\x01")
    buf += section(10, b"\x02" + sized(b"\x00" + code + b"\x0b") + sized(b"\x00\x0b"))
    if data is not None:
        buf += section(11, b"\x01\x00\x41" + leb(data) + b"\x0b" + sized(b"\x40\x00"))
    return buf.hex()


good = {
    "conformance": module(),
    "fixed four MiB": module(pages=b"\x01\x40\x40"),
    "growth opcode in data": module(data=40960),
    "trap at runtime": module(code=b"\x00"),
    "loop at runtime": module(code=bytes.fromhex("0340 0c00 0b 4100")),
}
bad = {
    "malformed": module()[:-2],
    "unknown opcode": module(code=b"\xff"),
    "wrong signature": module(param=0x7e),
    "wrong export": module(name=b"tick"),
    "extra export": module(extra=True),
    "import": module(imported=True),
    "start": module(start=True),
    "table": module(table=True),
    "unbounded memory": module(pages=b"\x00\x01"),
    "growing memory": module(pages=b"\x01\x01\x02"),
    "shared": module(pages=b"\x03\x01\x01"),
    "memory64": module(pages=b"\x05\x01\x01", code=b"\x41\x00"),
    "no pages": module(pages=b"\x01\x00\x00"),
    "over four MiB": module(pages=b"\x01\x41\x41"),
    "fixed memory growth instruction": module(code=bytes.fromhex("4100 4000")),
    "data in output": module(data=40959),
    "data outside memory": module(data=65535),
}
write("guest-module", {
    name: vector("preflight", {"module": raw}, {"ok": name in good})
    for name, raw in {**good, **bad}.items()
})


def words(*values):
    return b"".join(pack("<f" if isinstance(n, float) else "<I", n) for n in values)


def patch(data, index, value):
    return data[:index * 4] + words(value) + data[index * 4 + 4:]


def binding(n, ops=15):
    return dict(handle=n, generation=2, parent=0, root=n+100, instanceId=str(2**53 + n),
                visual="r" + str(n), itemGeneration=3, ops=ops)


def obj(n):
    return words(n, 2, 0, n+100, 0, n, 15, 23, -5., -6., 10., 12.,
                 *IDENTITY, *IDENTITY, 0., 1., 0., -3.)


def snapshot(count=1, evidence=0):
    return (words(*KEY, 555, 1920, 1080, 31, count, evidence, evidence, evidence, 0, 0)
            + b"".join(obj(n+1) for n in range(count))
            + b"".join(words(1, 1, 5, n+1, 1, 2, n, 5., 8., 4., 7., 8) for n in range(evidence))
            + b"".join(words(1, n+1, 5, 1, 0xffffffff, n+64) for n in range(evidence))
            + b"".join(words(n+1, n+1, 1, 2, 0, 2) for n in range(evidence)))


KEY = (1, 2, 3, 4, 65, 90)
IDENTITY = (1., 0., 0., 1., 0., 0.)
INPUT = snapshot()
GRANTS = [binding(1)]
OK = {"ok": True}
INVALID = {"error": "invalid_input"}


def submit(data, expected=INVALID, grants=GRANTS):
    return vector("snapshot", dict(input=data.hex(), bindings=grants), expected)


evidence = snapshot(evidence=1)
write("guest-snapshot", {
    "empty": submit(snapshot(0), OK, []),
    "one grant": submit(INPUT, OK),
    "ordered records": submit(evidence, OK),
    "maximum sections": submit(snapshot(64, 64), OK, [binding(i+1) for i in range(64)]),
    "version": submit(patch(INPUT, 0, 0)),
    "unknown current frame": submit(patch(INPUT, 5, 0xffffffff)),
    "unsupported capability": submit(patch(INPUT, 9, 63)),
    "header padding": submit(patch(INPUT, 14, 1)),
    "truncated": submit(INPUT[:-4]),
    "unaligned": submit(INPUT + b"\0"),
    "wrong section offset": submit(patch(evidence, 11, 0)),
    "65 events": submit(patch(INPUT, 11, 65)),
    "overflowing count": submit(patch(INPUT, 13, 0xffffffff)),
    "missing root": submit(patch(INPUT, 19, 0)),
    "nonfinite bounds": submit(patch(INPUT, 24, float("nan"))),
    "singular drawn": submit(patch(INPUT, 34, 0)),
    "unbound handle": submit(INPUT, INVALID, [binding(2)]),
    "self parent": submit(patch(INPUT, 18, 1), INVALID, [dict(binding(1), parent=1)]),
    "duplicate handle": submit(patch(snapshot(2), 44, 1), INVALID, GRANTS * 2),
    "unknown edge": submit(patch(evidence, 46, 8)),
    "unknown outcome": submit(patch(evidence, 59, 4)),
    "future picture": submit(patch(evidence, 62, 66)),
})


def command(handle=1, ops=1, palette=0, pose=IDENTITY, generation=2):
    return words(handle, generation, ops, palette, *pose)


def batch(*commands, redraw=0):
    return words(*KEY, len(commands), redraw) + b"".join(commands)


def check(output, expected=None, grants=GRANTS, current=None, data=INPUT):
    now = dict(viewGeneration=2, layout=3, call=4, sequence=65, frame=90, bindings=grants)
    if current:
        now.update(current)
        expected = {"error": "stale_picture"}
    args = dict(input=data.hex(), bindings=grants, output=output.hex(), current=now)
    return vector("batch", args, expected or {"error": "invalid_batch"})


moved = [1., 0., 0., 1., 2., -5.]
draw = batch(command(ops=7, palette=1, pose=moved), redraw=1)
empty = batch()
write("guest-batch", {
    "conformance": check(empty, dict(ok=True, commands=[], redraw=False)),
    "transform raise highlight": check(draw, dict(ok=True, redraw=True, commands=[
        dict(handle=1, generation=2, ops=7, palette=1, pose=moved)])),
    "reset": check(batch(command(ops=8)), dict(ok=True, redraw=False, commands=[
        dict(handle=1, generation=2, ops=8, palette=0, pose=IDENTITY)])),
    "64 commands": check(batch(*(command(i+1) for i in range(64))), dict(ok=True, redraw=False,
        commands=[dict(handle=i+1, generation=2, ops=1, palette=0, pose=IDENTITY) for i in range(64)]),
        grants=[binding(i+1) for i in range(64)], data=snapshot(64)),
    "unknown handle": check(batch(command(2))),
    "unauthorized raise": check(draw, grants=[binding(1, 5)]),
    "unauthorized redraw": check(draw, data=patch(INPUT, 9, 15)),
    "stale generation": check(batch(command(generation=1))),
    "duplicate": check(batch(command(), command())),
    "reject entire batch": check(batch(command(), command(2, ops=16)),
                                 grants=[binding(1), binding(2)], data=snapshot(2)),
    "reset mixed": check(batch(command(ops=9))),
    "bad palette": check(batch(command(ops=4, palette=256))),
    "unexpected palette": check(batch(command(palette=1))),
    "pose without transform": check(batch(command(ops=2, pose=moved))),
    "empty operation": check(batch(command(ops=0))),
    "invalid redraw": check(batch(redraw=2)),
    "stale echo": check(patch(draw, 3, 5)),
    "same frame wrong transaction": check(patch(draw, 4, 64)),
    "singular": check(patch(draw, 12, 0)),
    "nonfinite": check(patch(draw, 17, float("inf"))),
    "overflowing corner": check(patch(draw, 12, 1.e38)),
    "short header": check(empty[:-4]),
    "unaligned": check(draw + b"\0"),
    "trailing bytes": check(draw + words(1)),
    "wrong command offset": check(patch(draw, 6, 2)),
    "65 commands": check(batch(*([command()] * 65))),
    "over output limit": check(bytes(8193)),
    "layout changed": check(draw, current={"layout": 4}),
    "next call": check(draw, current={"call": 5}),
    "later transaction same frame": check(draw, current={"sequence": 66}),
    "expired": check(draw, current={"bindings": []}),
    "new instance": check(draw, current={"bindings": [dict(binding(1), instanceId="9007199254740992")]}),
    "reused root": check(draw, current={"bindings": [dict(binding(1), itemGeneration=4)]}),
    "lost permission": check(draw, current={"bindings": [binding(1, 1)]}),
})
