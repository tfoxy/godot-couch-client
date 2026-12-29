"""Process and client launchers for the session fixtures."""
import contextlib
import os
import re
import signal
import subprocess
from threading import Thread


@contextlib.contextmanager
def launch(path, command, *, redact=None, **env):
    with path.open("w", buffering=1) as log, subprocess.Popen(
        command, env=dict(os.environ, **env), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, start_new_session=True,
    ) as child:
        def record(line):
            log.write(line.replace(redact, "<local host>") if redact else line)

        def read(pattern):
            for line in child.stdout:
                record(line)
                if match := re.search(pattern, line):
                    return match
            raise RuntimeError(f"Missing {pattern} in {path}")

        def drain():
            for line in child.stdout:
                record(line)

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


def player(stack, folder, size, address=None, *, editor, out, dist, fixture, redact=None):
    project = out / "project"
    width, height = size.split("x")
    if address is None:
        args = ["node", f"web/tests/session-{fixture}.mjs", project / "test.crt", out / "key.pem", dist, folder, size]
        return stack.enter_context(launch(folder / "client.log", args, redact=redact))
    args = ["gamescope", "--backend", "headless", "-W", width, "-H", height, "-w", width, "-h", height,
            "--", "sh", "-c", 'status=$1; shift; "$@"; echo $? > "$status"', "fixture", folder / "exit",
            editor, "--display-driver", "x11", "--audio-driver", "Dummy", "--path", project,
            "--max-fps", "30", "--resolution", size, "--script", f"res://session_{fixture}_native.gd",
            "--", address, folder]
    return stack.enter_context(launch(folder / "client.log", args,
                                      XDG_SESSION_TYPE="x11", XDG_DATA_HOME=str(folder / "data")))
