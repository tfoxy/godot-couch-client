"""Listen to a captured sample through the installed site and the host's seat relay."""
import os
from pathlib import Path
import shutil
import signal
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from session_helpers import send
from session_joint import deadline, session


def run(out, rs, assembly, dist):
    # Use the shared capture scene and seat fixture with just one web player.
    scene = out / "scene"
    (scene / ".godot").mkdir(parents=True)
    (scene / ".godot/global_script_class_cache.cfg").write_text("list=[]\n")
    for name in ("loader.gd", "scale.tscn", "project.godot"):
        shutil.copy(rs / "fixtures/capture-scale" / name, scene)
    shutil.copy(Path(__file__).with_name("session_shared_capture.gd"), scene / "scale.gd")
    (out / "project").mkdir()
    shutil.copy(out / "cert.pem", out / "project/test.crt")

    with session((None, out, rs, assembly, dist), "sound", ("web",), sound=True) as game:
        role, = game.platforms
        game.join(role, "C")
        level = game.command(role, "sound", r"^WEB_SOUND (.+)$")
        send(game.host, "sound")
        counts = game.read_host(r"^session sound opens=(\d+) closes=(\d+)$")
        assert counts.groups() == ("1", "0"), counts[0]
        print(f"Web seat sound: {level[1]}, {counts[0]}", flush=True)


if __name__ == "__main__":
    for key in list(os.environ):
        if key.startswith(("GRC_", "RS_", "SESSION_HOST_WT_")):
            del os.environ[key]
    signal.signal(signal.SIGALRM, deadline)
    try:
        run(*map(Path, sys.argv[1:]))
    except Exception:
        log = Path(sys.argv[1]) / "sound/0-web/client.log"
        if log.exists():
            print(log.read_text(), file=sys.stderr)
        raise
