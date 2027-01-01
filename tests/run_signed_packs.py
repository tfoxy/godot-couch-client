"""Check the signing CLI and Godot against the same manifest and PCK vectors."""

import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


def openssl(*args, data=None):
    return subprocess.run(["openssl", *args], input=data, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, check=True).stdout


def b64(data):
    return base64.b64encode(data).decode("ascii")


def signed_envelope(inner, key, public_key):
    raw = json.dumps(inner, separators=(",", ":")).encode()
    signature = openssl("dgst", "-sha256", "-sign", key, data=raw)
    return {"format": 2, "manifest": b64(raw), "signature": b64(signature), "publicKeyPem": public_key}


def settings3_cases(repo, vectors):
    # Format-3 settings and presets, plus the demo pack's own fields, reach the shell and the signer unchanged.
    for name, case in json.loads((vectors / "settings-3.json").read_text()).items():
        reason = "" if case["validSettings"] and case["validPresets"] else (
            "invalid manifest settings" if not case["validSettings"] else "invalid manifest presets")
        yield f"settings3-{name}", {"format": 3, "settings": case["settings"], "presets": case["presets"]}, reason
    demo = json.loads((repo / "scripts/demo-pack-fields.json").read_text())
    yield "settings3-demo-pack-fields", {key: demo[key] for key in ("format", "settings", "presets")}, ""


def settings_cases(vectors):
    for name, schema in json.loads((vectors / "settings.json").read_text()).items():
        reason = "" if name == "valid" else "invalid manifest settings"
        yield f"settings-{name}", schema, reason


def write_envelope_cases(vectors, scratch):
    envelope = json.loads((vectors / "manifest.json").read_text())
    inner = json.loads(base64.b64decode(envelope["manifest"]))
    main_key = vectors / "test-only-key.pem"
    extra_keys = {}
    for bits in (2048, 3072):
        key = scratch / f"extra-{bits}.pem"
        openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", f"rsa_keygen_bits:{bits}", "-out", key)
        extra_keys[bits] = (key, openssl("pkey", "-in", key, "-pubout").decode("ascii"))

    cases = {}

    def add(name, payload, reason):
        (scratch / f"{name}.json").write_text(json.dumps(payload))
        cases[name] = reason

    def signed(name, changes, reason):
        add(name, signed_envelope(inner | changes, main_key, envelope["publicKeyPem"]), reason)

    add("valid-vector", envelope, "")
    add("wrong-key", envelope | {"publicKeyPem": extra_keys[3072][1]}, "invalid manifest signature")
    for field in ("signature", "manifest"):
        value = bytearray(base64.b64decode(envelope[field]))
        value[len(value) // 2] ^= 1
        add("flipped-" + field, envelope | {field: b64(value)}, "invalid manifest signature")
    add("outer-format-1", envelope | {"format": 1}, "This host needs a newer app")
    add("outer-unknown-key", envelope | {"extra": True}, "invalid manifest envelope fields")
    add("outer-missing-key", {k: v for k, v in envelope.items() if k != "signature"}, "invalid manifest envelope fields")
    signed("inner-format-1", {"format": 1}, "This host needs a newer app")
    for kind, value in (("string", "2"), ("boolean", True), ("array", []), ("object", {}), ("null", None)):
        add("outer-format-" + kind, envelope | {"format": value}, "This host needs a newer app")
        signed("inner-format-" + kind, {"format": value}, "This host needs a newer app")
    signed("inner-unknown-key", {"extra": True}, "invalid signed manifest fields")
    signed("inner-format-3-without-presets", {"format": 3}, "invalid signed manifest fields")
    signed("inner-format-2-with-presets", {"presets": []}, "invalid signed manifest fields")
    add("inner-missing-key", signed_envelope(
        {k: v for k, v in inner.items() if k != "publisher"}, main_key, envelope["publicKeyPem"],
    ), "invalid signed manifest fields")
    signed("entry-outside-prefix", {"entry": "res://other/entry.tscn"}, "entry scene is outside the pack prefix or is not a .tscn")
    signed("entry-traversal", {"entry": "res://packs/vector/../entry.tscn"}, "entry scene is outside the pack prefix or is not a .tscn")
    signed("api-excludes-1", {"coreApi": {"min": 2, "max": 3}}, "unsupported coreApi range")
    signed("fractional-size", {"size": 1.5}, "invalid pack size")
    signed("non-string-protocol", {"renderStream": [1]}, "invalid renderStream array")
    add("rsa-2048", signed_envelope(inner, *extra_keys[2048]), "publisher key must be RSA with at least 3072 bits")
    for name, schema, reason in settings_cases(vectors):
        signed(name, {"settings": schema}, reason)
    for name, overrides, reason in settings3_cases(vectors.parent.parent, vectors):
        signed(name, overrides, reason)
    # coreApi negotiation against shell ranges: the highest shared version runs; disjoint ranges say which way.
    ranges = {}
    for name, pack, shell, want in (
        ("1-only-on-1", (1, 1), (1, 1), {"core_api": 1}),
        ("1-only-on-1-2", (1, 1), (1, 2), {"core_api": 1}),
        ("2-only-on-1-2", (2, 2), (1, 2), {"core_api": 2}),
        ("1-3-on-1-2", (1, 3), (1, 2), {"core_api": 2}),
        ("2-3-on-1-2", (2, 3), (1, 2), {"core_api": 2}),
        ("3-4-on-1-2", (3, 4), (1, 2), {"direction": "too_new"}),
        ("2-3-on-1", (2, 3), (1, 1), {"direction": "too_new"}),
        ("0-0-on-1-2", (0, 0), (1, 2), {"direction": "too_old"}),
    ):
        range_name = "range-" + name
        (scratch / f"{range_name}.json").write_text(json.dumps(signed_envelope(
            inner | {"coreApi": {"min": pack[0], "max": pack[1]}}, main_key, envelope["publicKeyPem"])))
        ranges[range_name] = {"shell": list(shell), **want}
    return cases, ranges, extra_keys[2048][0]


PCK_CASES = {
    "valid": "",
    "valid-engine-files": "",
    "valid-v4": "",
    "traversal": "PCK path is not allowed:",
    "out-of-prefix": "PCK path is not allowed:",
    "app-extension": "PCK path is not allowed: res://shell/extensions/extension.gd",
    "native-extension": "PCK path is not allowed:",
    "extension-list": "PCK path is not allowed:",
    "encrypted-directory": "PCK directory is encrypted or sparse",
    "sparse": "PCK directory is encrypted or sparse",
    "encrypted-file": "PCK file is encrypted, a delta or marked for removal:",
    "removed-file": "PCK file is encrypted, a delta or marked for removal:",
    "delta-file": "PCK file is encrypted, a delta or marked for removal:",
    "delta-file-v3": "PCK file is encrypted, a delta or marked for removal:",
    "sparse-v4": "PCK directory is encrypted or sparse",
    "duplicate": "duplicate PCK path:",
    "bad-offset": "PCK file range is out of bounds:",
    "bad-directory-offset": "PCK header offset is out of bounds",
    "bad-path-length": "PCK path length is out of bounds",
    "trailing-header": "PCK must start with a version 3 or 4 header",
    "version-2": "PCK must start with a version 3 or 4 header",
    "version-5": "PCK must start with a version 3 or 4 header",
    "pack-class": "PCK class cache contains a pack class",
    "double-slash": "PCK path is not allowed:",
    "backslash": "PCK path is not allowed:",
    "nested-import": "PCK path is not allowed:",
}


def main():
    repo, scratch, editor = map(Path, sys.argv[1:])
    vectors = repo / "docs/vectors"
    fields = (vectors / "fields.json").read_text()
    key = vectors / "test-only-key.pem"
    pem = (vectors / "test-only-key.pub.pem").read_bytes()
    fingerprint = (vectors / "fingerprint.txt").read_text().strip()
    envelopes, ranges, small_key = write_envelope_cases(vectors, scratch)
    fixtures = scratch / "pcks"
    subprocess.run([sys.executable, repo / "scripts/make-pck-fixtures.py", fixtures], check=True)
    (scratch / "cases.json").write_text(json.dumps({
        "fingerprint": fingerprint, "envelopes": envelopes, "ranges": ranges, "pcks": PCK_CASES,
    }))

    checks = {}

    def check(name, ok, details=""):
        checks[name] = bool(ok)
        print(("PASS  " if ok else "FAIL  ") + name + (f": {details}" if not ok else ""))

    def sign(name, case, private_key=key, field_json=fields):
        out = scratch / name
        result = subprocess.run([
            sys.executable, repo / "tools/sign-pack.py", "--pck", fixtures / (case + ".pck"),
            "--fields", field_json, "--key", private_key, "--out", out,
        ], capture_output=True, text=True)
        (scratch / f"python-{name}.log").write_text(result.stdout + result.stderr)
        return result, out

    der = openssl("pkey", "-pubin", "-outform", "DER", data=pem)
    check("Python DER fingerprint matches the committed fingerprint", hashlib.sha256(der).hexdigest() == fingerprint)
    for case, reason in PCK_CASES.items():
        result, out = sign("tool-" + case, case)
        if reason:
            check("signer refuses " + case, result.returncode == 1 and reason in result.stderr and not out.exists(),
                  result.stdout + result.stderr)
        else:
            pck = (fixtures / f"{case}.pck").read_bytes()
            sha = hashlib.sha256(pck).hexdigest()
            check("signer accepts " + case, result.returncode == 0 and result.stdout.strip() == fingerprint
                  and (out / (sha + ".pck")).read_bytes() == pck, result.stdout + result.stderr)
            if case == "valid":
                check("signer reproduces the golden envelope",
                      (out / "manifest.json").read_bytes() == (vectors / "manifest.json").read_bytes())
    result, out = sign("tool-rsa-2048", "valid", small_key)
    check("signer refuses RSA-2048", result.returncode == 1 and "at least 3072 bits" in result.stderr and not out.exists(),
          result.stdout + result.stderr)
    for name, schema, reason in settings_cases(vectors):
        result, out = sign(name, "valid", field_json=json.dumps(json.loads(fields) | {"settings": schema}))
        ok = (result.returncode == 1 and reason in result.stderr and not out.exists()) if reason else (
            result.returncode == 0 and (out / "manifest.json").is_file()
        )
        check("signer " + name, ok, (result.stdout + result.stderr).strip())
    for scalar in ("null", "1", "false"):
        result, out = sign("signer-scalar-fields-" + scalar, "valid", field_json=scalar)
        check("signer refuses scalar fields " + scalar, result.returncode == 1
              and "invalid manifest fields" in result.stderr and not out.exists(), result.stdout + result.stderr)
    for name, overrides, reason in settings3_cases(repo, vectors):
        result, out = sign(name, "valid", field_json=json.dumps(json.loads(fields) | overrides))
        ok = (result.returncode == 1 and reason in result.stderr and not out.exists()) if reason else (
            result.returncode == 0 and (out / "manifest.json").is_file()
            and json.loads(base64.b64decode(json.loads((out / "manifest.json").read_text())["manifest"]))["format"] == 3
        )
        check("signer " + name, ok, (result.stdout + result.stderr).strip())
    print(f"Python signed pack cases: {sum(checks.values())} passed, {len(checks) - sum(checks.values())} failed, 0 skipped")

    project = scratch / "project"
    shutil.copytree(repo / "shell/packs", project / "shell/packs", ignore=shutil.ignore_patterns("*.uid"))
    shutil.copy2(repo / "tests/signed_packs_test.gd", project / "signed_packs_test.gd")
    (project / "shell/ui").mkdir()
    for name in ("texts.gd", "text_catalogues.gd"):
        shutil.copy2(repo / "shell/ui" / name, project / "shell/ui" / name)
    (project / "project.godot").write_text("config_version=5\n")
    env = dict(os.environ, XDG_DATA_HOME=str(scratch / "user-data"), COUCHCLIENT_LANG="en")
    for name in ("DISPLAY", "WAYLAND_DISPLAY"):
        env.pop(name, None)
    godot_ok = True
    for name, args in [
        ("parse-test", ["--check-only", "-s", "res://signed_packs_test.gd"]),
        ("godot-tests", ["-s", "res://signed_packs_test.gd", "--", scratch]),
    ]:
        result = subprocess.run(
            [editor, "--headless", "--path", project, *args],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60,
        )
        (scratch / f"{name}.log").write_text(result.stdout)
        print(result.stdout, end="")
        godot_ok &= result.returncode == 0 and not any(
            line.startswith(("SCRIPT ERROR:", "ERROR:", "WARNING:")) for line in result.stdout.splitlines()
        )
    return int(not (all(checks.values()) and godot_ok))


if __name__ == "__main__":
    sys.exit(main())
