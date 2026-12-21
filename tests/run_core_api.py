"""Exercise the staged shell and its core API with headless Godot."""
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import socket
import subprocess
import sys

from run_signed_packs import signed_envelope


def main():
    repo, receiver, scratch = map(Path, sys.argv[1:])
    project = scratch / "shell"
    subprocess.run(
        [sys.executable, repo / "scripts/stage-shell.py", receiver, project, "--legacy"],
        check=True,
    )
    shutil.copytree(repo / "tests", project / "tests")
    shutil.copy2(repo / "pack-demo/packs/demo/core_api_fixture.tscn", project / "tests")
    shutil.copytree(repo / "docs/vectors/core-api", project / "docs/vectors/core-api")
    env = os.environ.copy()
    for name in ("DISPLAY", "WAYLAND_DISPLAY", "COUCHCLIENT_TEST_UNSET", "RS_RECEIVER_RECEIVED_MAX_BYTES"):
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
    for script in ("shell.gd", "shell/api/shell_api.gd", "shell/api/shell_api_v2.gd",
                   "shell/render_stream/render_stream_view.gd", "tests/shell_api_test.gd",
                   "tests/shell_api_settings_test.gd", "tests/shell_api_metrics_test.gd",
                   "shell/packs/manifest.gd", "shell/packs/pck_check.gd",
                   "tests/make_entry_pack.gd", "tests/approve_publisher_test.gd",
                   "tests/assert_hosts_screen.gd", "tests/shell_options_test.gd",
                   "tests/session_flow_test.gd", "tests/pack_management_test.gd",
                   "shell/packs/pack_index.gd", "shell/storage/pack_settings.gd",
                   "shell/storage/player_settings.gd", "shell/ui/hosts_screen.gd",
                   "shell/ui/packs_screen.gd", "shell/ui/pack_settings_screen.gd",
                   "shell/ui/confirm_dialog.gd"):
        require_ok(run(Path(script).stem + "-parse.log", "--check-only", "-s", "res://" + script))
    api = run(
        "api.log", "-s", "res://tests/shell_api_test.gd", "--",
        "--rs-env=COUCHCLIENT_TEST_BOTH=arg",
        "--rs-env=COUCHCLIENT_TEST_ARG=first",
        "--rs-env=COUCHCLIENT_TEST_ARG=two=2",
    )
    print(api.stdout, end="")
    settings = run("settings.log", "-s", "res://tests/shell_api_settings_test.gd")
    print(settings.stdout, end="")
    require_ok(settings)
    metrics = run("metrics.log", "-s", "res://tests/shell_api_metrics_test.gd")
    print(metrics.stdout, end="")
    require_ok(metrics)
    options = run("options.log", "-s", "res://tests/shell_options_test.gd")
    print(options.stdout, end="")
    require_ok(options)
    management = run("pack-management.log", "-s", "res://tests/pack_management_test.gd")
    print(management.stdout, end="")
    require_ok(management)

    vectors = repo / "docs/vectors"
    key = vectors / "test-only-key.pem"
    public_key = (vectors / "test-only-key.pub.pem").read_text()
    fingerprint = (vectors / "fingerprint.txt").read_text().strip()
    fields = json.loads((vectors / "fields.json").read_text())
    pack = scratch / "fixture.pck"
    packs = scratch / "client-pack"
    packs.mkdir()

    def publish_fixture(scene, *, undersize=False, outer_format=2, bad_engine=False, missing_entry=False,
                        bad_sha=False, out_of_prefix=False, fixture_fields=None):
        manifest_fields = fields if fixture_fields is None else fixture_fields
        args = ["--out-of-prefix"] if out_of_prefix else []
        require_ok(run("make-pack.log", "-s", "res://tests/make_entry_pack.gd", "--", pack,
                       "res://tests/" + scene, manifest_fields["entry"], *args))
        data = pack.read_bytes()
        if bad_engine:
            data = data[:8] + bytes([100, 0, 0, 0]) + data[12:]
        sha = "0" * 64 if bad_sha else hashlib.sha256(data).hexdigest()
        (packs / (sha + ".pck")).write_bytes(data)
        manifest = {"format": 2, **manifest_fields, "sha256": sha, "size": len(data) - int(undersize)}
        if missing_entry:
            manifest["entry"] = "res://packs/vector/missing.tscn"
        envelope = signed_envelope(manifest, key, public_key)
        envelope["format"] = outer_format
        (packs / "manifest.json").write_text(json.dumps(envelope))

    approval_cases = {"cancel": 7, "approve": 7, "conflict": 9, "save-fails": 7}
    negotiation_cases = json.loads((vectors / "core-api/negotiation.json").read_text())
    settings_cases = json.loads((vectors / "core-api/settings.json").read_text())
    settings_total = 5 + sum(1 + ("stored" in case) + len(case["steps"]) for case in settings_cases.values())
    metrics_cases = json.loads((vectors / "core-api/metrics.json").read_text())
    metrics_total = 76 + sum(1 + sum(step["method"] == "snapshot" for step in case)
                             for case in metrics_cases.values())
    cases = [
        ("missing-hook", "pack_without_init.tscn", True, True, "entry scene must implement _shell_init(api)"),
        ("wrong-arity", "pack_wrong_init.tscn", True, True, "entry scene must implement _shell_init(api)"),
        ("oversize-body", "pack_without_init.tscn", True, False, "pack body exceeds manifest size"),
        ("bad-sha", "pack_with_init.tscn", True, False, "sha256 mismatch; pack not loaded"),
        ("out-of-prefix", "pack_with_init.tscn", True, False, "PCK path is not allowed: res://outside.txt"),
        ("string-format", "pack_without_init.tscn", False, False, "This host needs a newer app"),
        ("cache-write", "pack_with_init.tscn", True, False, "cannot write pack cache"),
        ("load-resource-pack", "pack_with_init.tscn", True, False, "load_resource_pack failed"),
        ("entry-unavailable", "pack_with_init.tscn", True, True, "entry scene unavailable"),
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
            passed = sum(line.startswith("PASS  ") for line in
                         (api.stdout + settings.stdout + metrics.stdout + options.stdout + management.stdout).splitlines())
            for name, scene, trust, mounted, reason in cases:
                # Isolate HTTP tests from the previous case's cache.
                env["XDG_DATA_HOME"] = str(scratch / (name + "-data"))
                if name == "cache-write":
                    user_dir = Path(env["XDG_DATA_HOME"]) / "godot/app_userdata/Couch Client"
                    user_dir.mkdir(parents=True)
                    (user_dir / "packs").touch()
                publish_fixture(
                    scene, undersize=name == "oversize-body", outer_format="2" if name == "string-format" else 2,
                    bad_engine=name == "load-resource-pack", missing_entry=name == "entry-unavailable",
                    bad_sha=name == "bad-sha", out_of_prefix=name == "out-of-prefix",
                )
                args = ["--trust-fingerprint=" + fingerprint] if trust else []
                launch = ["--connect=" + base]
                if name == "wrong-arity":
                    # The offline consumer still selects a separate host and pack server.
                    launch = ["--pack-base=" + base, "--host-origin=http://offline:13337"]
                result = run(
                    name + ".log", "-s", "res://tests/assert_hosts_screen.gd", "--",
                    *launch, "--expect-hosts-status=" + reason, *args,
                )
                print(result.stdout, end="")
                ok = (
                    result.returncode == 0
                    and "PASS  hosts screen: " + reason in result.stdout
                    and ("[shell] load_resource_pack succeeded:" in result.stdout) == mounted
                    and "[shell] refused: " + reason in result.stdout
                    and "Fixture entry ran pack code" not in result.stdout
                    and "Fixture entry entered the tree" not in result.stdout
                    and "SCRIPT ERROR:" not in result.stdout
                )
                print(("PASS" if ok else "FAIL") + "  shell refuses " + name)
                passed += ok
            for case in negotiation_cases:
                name = case["name"]
                env["XDG_DATA_HOME"] = str(scratch / (name + "-data"))
                publish_fixture("core_api_fixture.tscn", fixture_fields={
                    **fields, "packId": "demo", "entry": "res://packs/demo/core_api_fixture.tscn",
                    "coreApi": case["coreApi"],
                    "settings": [{"key": "music", "type": "bool", "label": "Music", "default": True}],
                })
                accepted = "core_api" in case
                reason = (f"Fixture negotiated coreApi {case['core_api']}" if accepted else case["refusal"])
                result = run(name + ".log", "-s", "res://tests/assert_hosts_screen.gd", "--",
                             "--connect=" + base, "--expect-hosts-status=" + reason,
                             "--trust-fingerprint=" + fingerprint)
                print(result.stdout, end="")
                ok = (
                    result.returncode == 0
                    and "PASS  hosts screen: " + reason in result.stdout
                    and ("[shell] load_resource_pack succeeded:" in result.stdout) == accepted
                    and not re.search(r"^(?:SCRIPT ERROR:|ERROR:|WARNING:)", result.stdout, re.M)
                )
                if accepted:
                    ok &= f"Core API fixture received version {case['core_api']}" in result.stdout
                else:
                    ok &= "[shell] refused: " + reason in result.stdout
                    ok &= "[shell] downloading pack" not in result.stdout
                    ok &= "Core API fixture received version" not in result.stdout
                print(("PASS" if ok else "FAIL") + f"  coreApi {name}: {reason}")
                passed += ok
            with socket.socket() as reserved:
                reserved.bind(("127.0.0.1", 0))
                port = reserved.getsockname()[1]
                env["XDG_DATA_HOME"] = str(scratch / "network-error-data")
                network = run(
                    "network-error.log", "-s", "res://tests/assert_hosts_screen.gd", "--",
                    f"--connect=http://127.0.0.1:{port}", "--expect-network-error",
                )
                print(network.stdout, end="")
                require_ok(network)
                passed += ("PASS  hosts screen: Could not reach the host" in network.stdout
                           and "[shell] HTTP failed: result=" in network.stdout)
            env["XDG_DATA_HOME"] = str(scratch / "session-flow-data")
            fields["settings"] = [{"key": "music", "type": "bool", "label": "Music", "default": True}]
            publish_fixture("pack_with_init.tscn")
            session = run(
                "session-flow.log", "-s", "res://tests/session_flow_test.gd", "--",
                "--test-origin=" + base, "--trust-fingerprint=" + fingerprint,
            )
            print(session.stdout, end="")
            require_ok(session)
            if session.stdout.count("[shell] load_resource_pack succeeded:") != 1:
                sys.exit("same-SHA sessions should mount exactly once")
            passed += sum(line.startswith("PASS  ") for line in session.stdout.splitlines())
            env["XDG_DATA_HOME"] = str(scratch / "lifecycle-data")
            lifecycle = run(
                "lifecycle.log", "-s", "res://tests/session_flow_test.gd", "--",
                "--test-origin=" + base, "--test-lifecycle", "--trust-fingerprint=" + fingerprint,
            )
            print(lifecycle.stdout, end="")
            require_ok(lifecycle)
            if lifecycle.stdout.count("[shell] load_resource_pack succeeded:") != 1:
                sys.exit("same-SHA resume should mount exactly once")
            passed += sum(line.startswith("PASS  ") for line in lifecycle.stdout.splitlines())
            env["XDG_DATA_HOME"] = str(scratch / "metrics-lifecycle-data")
            publish_fixture("pack_with_init.tscn", fixture_fields={**fields, "coreApi": {"min": 2, "max": 2}})
            metrics_lifecycle = run(
                "metrics-lifecycle.log", "-s", "res://tests/session_flow_test.gd", "--",
                "--test-origin=" + base, "--test-metrics-lifecycle", "--trust-fingerprint=" + fingerprint,
            )
            print(metrics_lifecycle.stdout, end="")
            require_ok(metrics_lifecycle)
            if metrics_lifecycle.stdout.count("[shell] load_resource_pack succeeded:") != 1:
                sys.exit("same-SHA metrics resume should mount exactly once")
            passed += sum(line.startswith("PASS  ") for line in metrics_lifecycle.stdout.splitlines())
            publish_fixture("pack_with_init.tscn")
            env["XDG_DATA_HOME"] = str(scratch / "debug-name-data")
            debug_name = run(
                "debug-name.log", "-s", "res://tests/session_flow_test.gd", "--",
                "--test-debug-name", "--pack-base=" + base, "--host-origin=http://offline:13337",
                "--trust-fingerprint=" + fingerprint, "--player-name= Offline player ",
            )
            print(debug_name.stdout, end="")
            require_ok(debug_name)
            passed += sum(line.startswith("PASS  ") for line in debug_name.stdout.splitlines())
            fields["publisher"]["name"] = "Test\npublisher"
            publish_fixture("pack_with_init.tscn")
            grouped_key = " ".join(fingerprint[pos:pos + 4] for pos in range(0, 32, 4)) + "\n"
            grouped_key += " ".join(fingerprint[pos:pos + 4] for pos in range(32, 64, 4))
            for action, count in approval_cases.items():
                env["XDG_DATA_HOME"] = str(scratch / (action + "-data"))
                result = run(
                    action + ".log", "-s", "res://tests/approve_publisher_test.gd", "--",
                    "--connect=" + base, grouped_key, "--" + action,
                )
                print(result.stdout, end="")
                run_ok = result.returncode == 0 and not re.search(
                    r"^(?:SCRIPT ERROR:|ERROR:|WARNING:)", result.stdout, re.M
                )
                if action == "cancel":
                    run_ok &= "[shell] refused: Publisher not approved" in result.stdout
                    run_ok &= "Fixture entry ran pack code" not in result.stdout
                elif action == "conflict":
                    run_ok &= "[shell] refused: Publisher key changed since you approved it" in result.stdout
                    run_ok &= "[shell] downloading pack" not in result.stdout
                    run_ok &= "Fixture entry ran pack code" not in result.stdout
                elif action == "save-fails":
                    run_ok &= "[shell] refused: cannot save publisher approval" in result.stdout
                    run_ok &= "[shell] downloading pack" not in result.stdout
                    run_ok &= "Fixture entry ran pack code" not in result.stdout
                else:
                    run_ok &= "Fixture entry ran pack code" in result.stdout
                passed += count if run_ok and f"Godot approval UI cases: {count} passed, 0 failed" in result.stdout else 0
        finally:
            server.terminate()
    total = (4 + settings_total + metrics_total + 8 + 19 + 30 + 8 + 3 + 1 + 52 + len(cases)
             + len(negotiation_cases) + sum(approval_cases.values()))
    print(f"Core API cases: {passed} passed, {total - passed} failed, 0 skipped")
    return int(api.returncode != 0 or passed != total)


if __name__ == "__main__":
    sys.exit(main())
