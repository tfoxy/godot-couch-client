"""Exercise the staged shell and its core API with headless Godot."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


def main():
    repo, receiver, scratch = map(Path, sys.argv[1:])
    project = scratch / "shell"
    subprocess.run(
        [sys.executable, repo / "scripts/stage-shell.py", receiver, project],
        check=True,
    )
    shutil.copytree(repo / "tests", project / "tests")
    env = os.environ.copy()
    for name in ("DISPLAY", "WAYLAND_DISPLAY", "COUCHCLIENT_TEST_UNSET"):
        env.pop(name, None)
    env.update(
        XDG_DATA_HOME=str(scratch / "user-data"),
        COUCHCLIENT_TEST_BOTH="env",
        COUCHCLIENT_TEST_ARG="",
    )
    install = subprocess.check_output(
        ["mise", "where", "godot@4.5.1-stable"], cwd=repo, text=True,
    ).strip()
    editor = Path(install) / "Godot_v4.5.1-stable_linux.x86_64"
    godot = [editor, "--headless", "--path", project]

    def run(log, *args):
        result = subprocess.run(
            [*godot, *args], env=env, cwd=repo, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60,
        )
        (scratch / log).write_text(result.stdout)
        return result

    def require_ok(result):
        if result.returncode or any(line.startswith(("SCRIPT ERROR:", "ERROR:", "WARNING:"))
                                    for line in result.stdout.splitlines()):
            sys.exit(result.stdout)

    require_ok(run("import.log", "--import"))
    for script in ("shell.gd", "shell/api/shell_api.gd",
                   "shell/render_stream/render_stream_view.gd", "tests/shell_api_test.gd",
                   "tests/pack_without_init.gd"):
        require_ok(run(Path(script).stem + "-parse.log", "--check-only", "-s", "res://" + script))
    api = run(
        "api.log", "-s", "res://tests/shell_api_test.gd", "--",
        "--rs-env=COUCHCLIENT_TEST_BOTH=arg",
        "--rs-env=COUCHCLIENT_TEST_ARG=first",
        "--rs-env=COUCHCLIENT_TEST_ARG=two=2",
    )
    print(api.stdout, end="")

    pack = scratch / "fixture.pck"
    require_ok(run("make-pack.log", "-s", "res://tests/pack_without_init.gd", "--", pack))
    sha = hashlib.sha256(pack.read_bytes()).hexdigest()
    packs = scratch / "client-pack"
    packs.mkdir()
    pack.rename(packs / (sha + ".pck"))
    (packs / "manifest.json").write_text(json.dumps({
        "packVersion": "test", "sha256": sha, "entry": "res://fixture/entry.tscn",
    }))
    with subprocess.Popen(
        [sys.executable, repo / "scripts/serve-pack.py", "--directory", scratch, "--port", "0"],
        stdout=subprocess.PIPE, text=True,
    ) as server:
        try:
            line = server.stdout.readline()
            if not line.startswith("pack server: "):
                sys.exit("fixture pack server failed to start")
            base = line.removeprefix("pack server: ").strip()
            refused = run("refused.log", "--", "--pack-base=" + base)
        finally:
            server.terminate()
    print(refused.stdout, end="")
    refused_ok = (
        refused.returncode == 1
        and "[shell] load_resource_pack succeeded:" in refused.stdout
        and "[shell] refused: entry scene must implement _shell_init(api)" in refused.stdout
        and "Fixture entry entered the tree" not in refused.stdout
        and "SCRIPT ERROR:" not in refused.stdout
    )
    print(("PASS" if refused_ok else "FAIL") + "  shell refuses a mounted entry without _shell_init")
    passed = sum(line.startswith("PASS  ") for line in api.stdout.splitlines()) + refused_ok
    print(f"Core API cases: {passed} passed, {5 - passed} failed, 0 skipped")
    return int(api.returncode != 0 or passed != 5)


if __name__ == "__main__":
    sys.exit(main())
