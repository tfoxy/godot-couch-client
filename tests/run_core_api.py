"""Exercise the staged shell and its core API with headless Godot."""
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys

from run_signed_packs import signed_envelope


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
        command = [*godot, *args]
        try:
            result = subprocess.run(
                command, env=env, cwd=repo, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60,
            )
        except subprocess.TimeoutExpired as error:
            output = os.fsdecode(error.stdout or "")
            result = subprocess.CompletedProcess(command, 124, output + "\nGodot timed out after 60 s\n")
        (scratch / log).write_text(result.stdout)
        return result

    def require_ok(result):
        if result.returncode or any(line.startswith(("SCRIPT ERROR:", "ERROR:", "WARNING:"))
                                    for line in result.stdout.splitlines()):
            sys.exit(result.stdout)

    require_ok(run("import.log", "--import"))
    for script in ("shell.gd", "shell/api/shell_api.gd",
                   "shell/render_stream/render_stream_view.gd", "tests/shell_api_test.gd",
                   "shell/packs/manifest.gd", "shell/packs/pck_check.gd",
                   "tests/make_entry_pack.gd", "tests/approve_publisher_test.gd"):
        require_ok(run(Path(script).stem + "-parse.log", "--check-only", "-s", "res://" + script))
    api = run(
        "api.log", "-s", "res://tests/shell_api_test.gd", "--",
        "--rs-env=COUCHCLIENT_TEST_BOTH=arg",
        "--rs-env=COUCHCLIENT_TEST_ARG=first",
        "--rs-env=COUCHCLIENT_TEST_ARG=two=2",
    )
    print(api.stdout, end="")

    vectors = repo / "docs/vectors"
    key = vectors / "test-only-key.pem"
    public_key = (vectors / "test-only-key.pub.pem").read_text()
    fingerprint = (vectors / "fingerprint.txt").read_text().strip()
    fields = json.loads((vectors / "fields.json").read_text())
    pack = scratch / "fixture.pck"
    packs = scratch / "client-pack"
    packs.mkdir()

    def publish_fixture(scene, *, undersize=False, outer_format=2):
        require_ok(run("make-pack.log", "-s", "res://tests/make_entry_pack.gd", "--", pack, "res://tests/" + scene))
        data = pack.read_bytes()
        sha = hashlib.sha256(data).hexdigest()
        (packs / (sha + ".pck")).write_bytes(data)
        manifest = {"format": 2, **fields, "sha256": sha, "size": len(data) - int(undersize)}
        envelope = signed_envelope(manifest, key, public_key)
        envelope["format"] = outer_format
        (packs / "manifest.json").write_text(json.dumps(envelope))

    approval_cases = {"cancel": 6, "approve": 7, "conflict": 8}
    cases = [
        ("missing-hook", "pack_without_init.tscn", True, True, "entry scene must implement _shell_init(api)"),
        ("wrong-arity", "pack_wrong_init.tscn", True, True, "entry scene must implement _shell_init(api)"),
        ("oversize-body", "pack_without_init.tscn", True, False, "pack body exceeds manifest size"),
        ("string-format", "pack_without_init.tscn", False, False, "This host needs a newer app"),
    ]
    publish_fixture(cases[0][1])
    with (scratch / "server.log").open("w") as server_log, subprocess.Popen(
        [sys.executable, repo / "scripts/serve-pack.py", "--directory", scratch, "--port", "0"],
        stdout=subprocess.PIPE, stderr=server_log, text=True,
    ) as server:
        try:
            line = server.stdout.readline()
            if not line.startswith("pack server: "):
                sys.exit("fixture pack server failed to start")
            base = line.removeprefix("pack server: ").strip()
            passed = sum(line.startswith("PASS  ") for line in api.stdout.splitlines())
            for name, scene, trust, mounted, reason in cases:
                # Isolate HTTP tests from the previous case's cache.
                env["XDG_DATA_HOME"] = str(scratch / (name + "-data"))
                publish_fixture(
                    scene, undersize=name == "oversize-body", outer_format="2" if name == "string-format" else 2,
                )
                args = ["--trust-fingerprint=" + fingerprint] if trust else []
                result = run(name + ".log", "--", "--pack-base=" + base, *args)
                print(result.stdout, end="")
                ok = (
                    result.returncode == 1
                    and ("[shell] load_resource_pack succeeded:" in result.stdout) == mounted
                    and "[shell] refused: " + reason in result.stdout
                    and "Fixture entry ran pack code" not in result.stdout
                    and "Fixture entry entered the tree" not in result.stdout
                    and "SCRIPT ERROR:" not in result.stdout
                )
                print(("PASS" if ok else "FAIL") + "  shell refuses " + name)
                passed += ok
            fields["publisher"]["name"] = "Test\npublisher"
            publish_fixture("pack_with_init.tscn")
            grouped_key = " ".join(fingerprint[pos:pos + 4] for pos in range(0, 32, 4)) + "\n"
            grouped_key += " ".join(fingerprint[pos:pos + 4] for pos in range(32, 64, 4))
            for action, count in approval_cases.items():
                env["XDG_DATA_HOME"] = str(scratch / (action + "-data"))
                result = run(
                    action + ".log", "-s", "res://tests/approve_publisher_test.gd", "--",
                    "--pack-base=" + base, grouped_key, "--" + action,
                )
                print(result.stdout, end="")
                run_ok = result.returncode == 0 and not re.search(
                    r"^(?:SCRIPT ERROR:|ERROR:|WARNING:)", result.stdout, re.M
                )
                if action == "cancel":
                    run_ok &= "[shell] refused: publisher not approved" in result.stdout
                    run_ok &= "Fixture entry ran pack code" not in result.stdout
                elif action == "conflict":
                    run_ok &= "[shell] refused: Publisher key changed since you approved it" in result.stdout
                    run_ok &= "[shell] downloading pack" not in result.stdout
                    run_ok &= "Fixture entry ran pack code" not in result.stdout
                else:
                    run_ok &= "Fixture entry ran pack code" in result.stdout
                passed += count if run_ok and f"Godot approval UI cases: {count} passed, 0 failed" in result.stdout else 0
        finally:
            server.terminate()
    total = 4 + len(cases) + sum(approval_cases.values())
    print(f"Core API cases: {passed} passed, {total - passed} failed, 0 skipped")
    return int(api.returncode != 0 or passed != total)


if __name__ == "__main__":
    sys.exit(main())
