# Client pack format 2

A host serves a signed manifest at `GET /client-pack/manifest.json` and its Godot PCK at
`GET /client-pack/<sha256>.pck`. The manifest response is a UTF-8 JSON object with exactly
four keys.

```json
{
  "format": 2,
  "manifest": "<base64 of the inner manifest bytes>",
  "signature": "<base64 of the signature>",
  "publicKeyPem": "-----BEGIN PUBLIC KEY-----\n...\n-----END PUBLIC KEY-----\n"
}
```

The inner manifest is UTF-8 JSON with exactly these keys.

| Key | Value |
| --- | --- |
| `format` | The number 2. |
| `game` | A string of 1–64 characters. |
| `packId` | A string matching `^[a-z0-9][a-z0-9-]{0,31}$`. |
| `packVersion` | A string of 1–64 characters. |
| `sha256` | The SHA-256 of the PCK as 64 lowercase hexadecimal digits. |
| `size` | The PCK size in bytes, an integer from 1 to 268435456. |
| `entry` | A `.tscn` resource path under `res://packs/<packId>/`. Use ordinary path segments with forward slashes. |
| `coreApi` | An object with integer `min` and `max` keys and `min` ≤ `max`. The range must include the shell's current [core API version](core-api.md). |
| `renderStream` | An array of strings. |
| `settings` | An array. Validation of individual items is reserved for a later version of the shell. |
| `publisher` | An object with `id` matching `^[a-z0-9][a-z0-9-]{0,63}$` and a `name` string of 1–64 characters. |

Use standard padded base64 for the byte strings. Sign the **exact** inner manifest bytes
with RSA PKCS#1 v1.5 and SHA-256 using a key of at least 3072 bits. The fingerprint is
the lowercase hex SHA-256 of the DER SubjectPublicKeyInfo carried in the public PEM.
The shell responds with `This host needs a newer app` for an unsupported manifest format.

The shell requires a trusted fingerprint. The built-in list is currently empty. Development
runs in the Godot editor or a debug export can pass `--trust-fingerprint=<hex>` after
Godot's `--`. The shell checks `OS.is_debug_build()` so export release templates ignore
this argument. The shell caps the HTTP response at the declared size and verifies the
digest before mounting. Cached PCKs live at `user://packs/<packId>/<sha256>/pack.pck`
and are hashed again before use.

## PCK resources

Export a standalone Godot PCK with a version 3 header at byte zero and an unencrypted,
non-sparse directory. Each entry's path and file range must be in bounds. The shell
refuses duplicate paths and encrypted or removal entries.

Allowed resource paths are

- `res://packs/<packId>/**` for the pack's resources
- `res://.godot/imported/<one segment>` and `res://.godot/exported/**` for Godot imports and converted scenes
- `res://project.binary`, `res://.godot/global_script_class_cache.cfg` and `res://.godot/uid_cache.bin` for engine metadata

Use slash-separated paths with no empty, `.` or `..` segments. A directory path may omit
the leading `res://`. Paths ending in `.so`, `.dll`, `.dylib`, `.dex`, `.jar`, `.apk`, `.aar`,
or `.gdextension`, and files named `extension_list.cfg`, are refused. Pack scripts cannot
declare `class_name`. The shell checks the class cache for the literal `res://packs/`.

The shell mounts one pack per process with `replace_files=false`. Its resource and engine
metadata entries take precedence. Scene dependencies must supply usable resource paths even
when a pack UID is unavailable. The entry scene must implement `_shell_init(api)` with
one argument.

## Signing

Run `tools/sign-pack.py --pck <file> --fields '<json>' --key <private-pem> --out <dir>`.
Supply all inner manifest fields except `format`, `sha256`, and `size`, which the tool
fills in. The tool checks the PCK directory and uses the local OpenSSL CLI to sign it.
It prints the public key fingerprint and writes `manifest.json` and `<sha256>.pck`
to the output directory. Serve both files under `/client-pack/`.
