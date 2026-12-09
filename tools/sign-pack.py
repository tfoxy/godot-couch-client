#!/usr/bin/env python3
"""Validate a Godot PCK, then write its content-addressed file and signed manifest."""

import argparse
import base64
import hashlib
import json
from math import isfinite
from pathlib import Path
import re
import struct
import subprocess
from tempfile import NamedTemporaryFile


MAX_SIZE = 268435456
HEADER_SIZE = 104
PACK_DIR_ENCRYPTED = 1
PACK_SPARSE_BUNDLE = 4
PACK_FILE_ENCRYPTED = 1
PACK_FILE_REMOVAL = 2
ENTRY_METADATA = struct.Struct("<QQ16xI")
CLASS_CACHE = "res://.godot/global_script_class_cache.cfg"
IGNORED_FILES = {"res://project.binary", CLASS_CACHE, "res://.godot/uid_cache.bin"}
NATIVE_EXTENSIONS = ("so", "dll", "dylib", "dex", "jar", "apk", "aar", "gdextension")
FIELD_KEYS = {"game", "packId", "packVersion", "entry", "coreApi", "renderStream", "settings", "publisher"}


def clean_segments(path):
    return "\\" not in path and not {"", ".", ".."}.intersection(path.removeprefix("res://").split("/"))


def allowed_path(path, pack_id):
    if not clean_segments(path):
        return False
    name = path.rsplit("/", 1)[-1].lower()
    if name == "extension_list.cfg" or any(name.endswith("." + ext) for ext in NATIVE_EXTENSIONS):
        return False
    return (
        path.startswith(f"res://packs/{pack_id}/")
        or (path.startswith("res://.godot/imported/") and "/" not in path.removeprefix("res://.godot/imported/"))
        or path.startswith("res://.godot/exported/")
        or path in IGNORED_FILES
    )


def check_pck(data, pack_id):
    """Match the shell's standalone version 3 PCK directory checks."""
    length = len(data)
    if length < HEADER_SIZE or struct.unpack_from("<4sI", data) != (b"GDPC", 3):
        raise ValueError("PCK must start with a version 3 header")
    flags, file_base, directory = struct.unpack_from("<IQQ", data, 20)
    if flags & (PACK_DIR_ENCRYPTED | PACK_SPARSE_BUNDLE):
        raise ValueError("PCK directory is encrypted or sparse")
    if file_base > length or directory > length - 4:
        raise ValueError("PCK header offset is out of bounds")
    count, = struct.unpack_from("<I", data, directory)
    cursor = directory + 4
    if count * (4 + 1 + ENTRY_METADATA.size) > length - cursor:
        raise ValueError("PCK directory is truncated")
    seen = set()
    for _ in range(count):
        if length - cursor < 4:
            raise ValueError("PCK directory is truncated")
        path_size, = struct.unpack_from("<I", data, cursor)
        cursor += 4
        if not 0 < path_size <= length - cursor - ENTRY_METADATA.size:
            raise ValueError("PCK path length is out of bounds")
        raw = data[cursor : cursor + path_size].rstrip(b"\0")
        if b"\0" in raw:
            raise ValueError("PCK path is not allowed: embedded NUL")
        path = "res://" + raw.decode("utf-8").removeprefix("res://")
        if not allowed_path(path, pack_id):
            raise ValueError(f"PCK path is not allowed: {path}")
        if path in seen:
            raise ValueError(f"duplicate PCK path: {path}")
        seen.add(path)
        cursor += path_size
        offset, size, flags = ENTRY_METADATA.unpack_from(data, cursor)
        start = file_base + offset
        if start > length or size > length - start:
            raise ValueError(f"PCK file range is out of bounds: {path}")
        if flags & (PACK_FILE_ENCRYPTED | PACK_FILE_REMOVAL):
            raise ValueError(f"PCK file is encrypted or marked for removal: {path}")
        if path == CLASS_CACHE and data.find(b"res://packs/", start, start + size) != -1:
            raise ValueError("PCK class cache contains a pack class")
        cursor += ENTRY_METADATA.size


def short_string(value):
    return isinstance(value, str) and 1 <= len(value) <= 64


def matches(value, pattern):
    return isinstance(value, str) and re.fullmatch(pattern, value) is not None


def integer_value(value):
    return type(value) is int or (type(value) is float and isfinite(value) and value.is_integer())


def setting_number(value):
    if type(value) not in (int, float):
        return False
    try:
        return isfinite(value)
    except OverflowError:
        return False


def range_ticks(value, start, step):
    # Match Godot, which reads JSON numbers as doubles.
    value, start, step = map(float, (value, start, step))
    offset = value - start
    return offset / step if isfinite(offset) else value / step - start / step


def valid_setting_range(item):
    minimum, maximum, step, default = (item[key] for key in ("min", "max", "step", "default"))
    if not all(map(setting_number, (minimum, maximum, step, default))):
        return False
    minimum, maximum, step, default = map(float, (minimum, maximum, step, default))
    if minimum >= maximum or step <= 0 or not minimum <= default <= maximum:
        return False
    # Allow floating-point error from decimal steps such as 0.1 + 0.2.
    tolerance = 1e-9
    if range_ticks(maximum, minimum, step) > 1000 + tolerance:
        return False
    ticks = range_ticks(default, minimum, step)
    return isfinite(ticks) and abs(ticks - round(ticks)) <= tolerance


def valid_setting_enum(item):
    options = item["options"]
    if not isinstance(options, list) or not 1 <= len(options) <= 16:
        return False
    values = set()
    for option in options:
        if (not isinstance(option, dict) or option.keys() != {"value", "label"}
                or not isinstance(option["value"], str) or not 1 <= len(option["value"]) <= 32
                or not short_string(option["label"]) or option["value"] in values):
            return False
        values.add(option["value"])
    return isinstance(item["default"], str) and item["default"] in values


def valid_settings(schema):
    if not isinstance(schema, list) or len(schema) > 32:
        return False
    common = {"key", "type", "label", "default"}
    seen = set()
    for item in schema:
        if (not isinstance(item, dict) or not common <= item.keys()
                or not matches(item["key"], r"[a-z][a-z0-9_]{0,31}")
                or item["key"] in seen or not short_string(item["label"])):
            return False
        setting_type = item["type"]
        if setting_type == "bool":
            valid = item.keys() == common and isinstance(item["default"], bool)
        elif setting_type == "enum":
            valid = item.keys() == common | {"options"} and valid_setting_enum(item)
        elif setting_type == "range":
            valid = item.keys() == common | {"min", "max", "step"} and valid_setting_range(item)
        else:
            valid = False
        if not valid:
            return False
        seen.add(item["key"])
    return True


def validate_fields(fields):
    if not isinstance(fields, dict) or fields.keys() != FIELD_KEYS:
        raise ValueError("invalid manifest fields")
    if not short_string(fields["game"]) or not short_string(fields["packVersion"]):
        raise ValueError("invalid game or pack version")
    if not matches(fields["packId"], r"[a-z0-9][a-z0-9-]{0,31}"):
        raise ValueError("invalid pack ID")
    entry = fields["entry"]
    if (not isinstance(entry, str) or not entry.startswith(f'res://packs/{fields["packId"]}/')
            or not entry.endswith(".tscn") or not clean_segments(entry)):
        raise ValueError("entry scene is outside the pack prefix or is not a .tscn")
    api = fields["coreApi"]
    if (not isinstance(api, dict) or api.keys() != {"min", "max"}
            or not all(map(integer_value, api.values())) or api["min"] > api["max"]):
        raise ValueError("invalid coreApi range")
    if not isinstance(fields["renderStream"], list) or not all(isinstance(protocol, str) for protocol in fields["renderStream"]):
        raise ValueError("invalid renderStream array")
    if not valid_settings(fields["settings"]):
        raise ValueError("invalid manifest settings")
    publisher = fields["publisher"]
    if (not isinstance(publisher, dict) or publisher.keys() != {"id", "name"}
            or not matches(publisher["id"], r"[a-z0-9][a-z0-9-]{0,63}")
            or not short_string(publisher["name"])):
        raise ValueError("invalid publisher")


def openssl(*args, data=None):
    result = subprocess.run(["openssl", *args], input=data, capture_output=True)
    if result.returncode:
        raise ValueError("OpenSSL failed: " + result.stderr.decode(errors="replace").strip())
    return result.stdout


def encode(data):
    return base64.b64encode(data).decode("ascii")


def write_atomic(path, data):
    with NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        temp_path = Path(temporary.name)
        try:
            temporary.write(data)
            temporary.close()
            temp_path.replace(path)
        finally:
            temp_path.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pck", type=Path, required=True)
    parser.add_argument("--fields", type=json.loads, required=True, help="JSON object of manifest fields")
    parser.add_argument("--key", type=Path, required=True, help="RSA private PEM")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    try:
        validate_fields(args.fields)
        with args.pck.open("rb") as pack:
            data = pack.read(MAX_SIZE + 1)
        if not 1 <= len(data) <= MAX_SIZE:
            raise ValueError("invalid pack size")
        check_pck(data, args.fields["packId"])
        modulus = openssl("rsa", "-in", args.key, "-passin", "pass:", "-noout", "-modulus", data=b"")
        if int(modulus.strip().removeprefix(b"Modulus="), 16).bit_length() < 3072:
            raise ValueError("publisher key must be RSA with at least 3072 bits")
        pem = openssl("pkey", "-in", args.key, "-passin", "pass:", "-pubout", data=b"")
        der = ssl_pem_body(pem)
        sha = hashlib.sha256(data).hexdigest()
        inner = json.dumps(
            {"format": 2, **args.fields, "sha256": sha, "size": len(data)},
            ensure_ascii=False, allow_nan=False, separators=(",", ":"),
        ).encode("utf-8")
        signature = openssl(
            "dgst", "-sha256", "-sign", args.key, "-passin", "pass:",
            "-sigopt", "rsa_padding_mode:pkcs1", data=inner,
        )
        envelope = {
            "format": 2, "manifest": encode(inner), "signature": encode(signature), "publicKeyPem": pem.decode("ascii"),
        }
        args.out.mkdir(parents=True, exist_ok=True)
        write_atomic(args.out / (sha + ".pck"), data)
        write_atomic(args.out / "manifest.json", (json.dumps(envelope, indent=2) + "\n").encode("utf-8"))
        print(hashlib.sha256(der).hexdigest())
    except (OSError, ValueError) as error:
        parser.exit(1, f"sign-pack: {error}\n")


def ssl_pem_body(pem):
    # OpenSSL emits the public key as a PEM-wrapped DER SubjectPublicKeyInfo.
    return base64.b64decode(b"".join(pem.splitlines()[1:-1]), validate=True)


if __name__ == "__main__":
    main()
