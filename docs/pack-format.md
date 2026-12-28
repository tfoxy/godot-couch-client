# Client pack formats 2 and 3

A host serves a signed manifest at `GET /client-pack/manifest.json` and its Godot PCK at
`GET /client-pack/<sha256>.pck`. The manifest response is a UTF-8 JSON object with exactly
four keys. The outer envelope uses format 2 for both inner manifest formats.

```json
{
  "format": 2,
  "manifest": "<base64 of the inner manifest bytes>",
  "signature": "<base64 of the signature>",
  "publicKeyPem": "-----BEGIN PUBLIC KEY-----\n...\n-----END PUBLIC KEY-----\n"
}
```

The inner manifest is UTF-8 JSON with exactly the following keys for its format.

| Key | Value |
| --- | --- |
| `format` | The number 2 or 3. |
| `game` | A string of 1–64 characters. |
| `packId` | A string matching `^[a-z0-9][a-z0-9-]{0,31}$`. |
| `packVersion` | A string of 1–64 characters. |
| `sha256` | The SHA-256 of the PCK as 64 lowercase hexadecimal digits. |
| `size` | The PCK size in bytes, an integer from 1 to 268435456. |
| `entry` | A `.tscn` resource path under `res://packs/<packId>/`. Use ordinary path segments with forward slashes. |
| `coreApi` | An object with integer `min` and `max` keys and `min` ≤ `max`. The range must overlap the range of [core API versions](core-api.md) the shell implements; the pack runs at the highest version both share. A shell refuses a disjoint range and tells the player whether the app or the pack is too old. |
| `renderStream` | An array of strings. |
| `settings` | An array of up to 32 setting definitions in format 2 or 64 in format 3. See [Pack settings](#pack-settings). |
| `presets` | Required in format 3 and refused in format 2. An array of up to six presets. See [Format 3 settings and presets](#format-3-settings-and-presets). |
| `publisher` | An object with `id` matching `^[a-z0-9][a-z0-9-]{0,63}$` and a `name` string of 1–64 characters. |

Use standard padded base64 for the byte strings. Sign the **exact** inner manifest bytes
with RSA PKCS#1 v1.5 and SHA-256 using a key of at least 3072 bits. The fingerprint is
the lowercase hex SHA-256 of the DER SubjectPublicKeyInfo carried in the public PEM.
The shell responds with `This host needs a newer app` for an unsupported manifest format.

The shell caps the HTTP response at the declared size and verifies the digest before
mounting. Cached PCKs live at `user://packs/<packId>/<sha256>/pack.pck` and are hashed
again before use.

After mounting, the shell saves the verified inner manifest bytes as `manifest.json` alongside the PCK.
The pack index at `user://packs/index.json` records each cache entry's version, publisher, size and
last use. At startup, the shell removes cached packs unused for 30 days, sparing the mounted pack.

## Pack settings

In format 2, every item is an object with exactly the common fields and any additional fields
for its type. Format 3 also allows the metadata fields below.

| Field | Value |
| --- | --- |
| `key` | A unique string matching `^[a-z][a-z0-9_]{0,31}$`. |
| `type` | `bool`, `enum` or `range`. |
| `label` | A display string of 1–64 characters. |
| `default` | A valid value of the declared type. |

- A `bool` has a JSON boolean value and no additional fields.
- An `enum` adds `options`, an array of 1–16 objects with exactly `value` and `label`.
  Each `value` is a unique string of 1–32 characters and each `label` is a string of 1–64
  characters. The default is one of the option values.
- A `range` adds the finite numbers `min`, `max` and `step`. Its minimum is less than its
  maximum, its step is positive, and `(max - min) / step` is at most 1000. Values are numbers
  within the bounds at whole steps from `min`. Decimal step comparisons allow for floating-point rounding
  up to 0.001 of a step, within the bounds and the selectable tick range.

The shell displays labels as single-line text using the approval screen's sanitization. Pack setting
labels have no translation keys in this version. An invalid schema refuses the manifest.

### Format 3 settings and presets

Format 3 allows up to 64 settings. Each definition retains the common and per-type fields
above, and may include any of the following metadata. Other fields are refused.

| Field | Value | Default when absent |
| --- | --- | --- |
| `group` | `performance`, `display`, `controls`, `sound` or `advanced`. | `performance` |
| `impact` | An array of 1–4 unique values from `fps`, `delay`, `sharpness`, `battery`. | No impact tags |
| `scope` | `device` or `host` (affects every player on the host). | `device` |
| `applies` | `live`, `reconnect` or `session`. | `session` |
| `platforms` | An array of 1–2 unique values from `native`, `web`. | Both platforms |
| `help` | A display string of 1–200 characters. | No help text |
| `visibleWhen` | An object with exactly `key` and `equals`. | Always visible |

`visibleWhen.key` must refer to an earlier definition in the settings array, and `equals`
must be a valid value for that definition. The referenced definition's effective platforms
must include every platform of the dependent definition. An item is visible only if its
referenced item is visible and its resolved value equals `equals`. The rule applies
transitively through earlier definitions. Range values match at the same selectable step
to account for floating-point rounding. The `visibleWhen` condition determines whether a setting
applies independently of whether Advanced is expanded, so a dependent row in another group stays
shown when its condition matches and Advanced is collapsed.

A format-3 manifest requires a `presets` array of at most six objects. Each has exactly
`id`, `label` and `values`, with an optional `hint`.

| Field | Value |
| --- | --- |
| `id` | A unique string matching `^[a-z][a-z0-9_]{0,31}$`. |
| `label` | A display string of 1–24 characters. |
| `hint` | When present, a display string of 1–32 characters. |
| `values` | An object with 1–64 entries. Every key must name a declared setting, and every value must be valid for it. |

Help text, preset labels and hints use the same single-line sanitization as setting labels.
The shell shows groups in the order above, preserving array order within each group, and
starts with Advanced collapsed. It excludes non-native settings from both the screen and
resolved values. Saved values invalid under the current definition are replaced with its
default. Visibility controls the screen independently of saved-value resolution.

Choosing a preset writes its declared values for native settings. A preset is selected when
all its native values match the current values. Presets with no native values are hidden.
A pack running at coreApi 1 gets every setting change at the next session; the native shell
displays the `applies` metadata as a tag when it differs from `session`. A pack running at
coreApi 2 can also take `live` changes during the session and `reconnect` changes when it
reopens its transport; see [core API](core-api.md).

## Trust

The shell checks publisher trust after it verifies the signed manifest and before it
fetches or mounts a pack. It applies these rules in order.

1. A fingerprint in `shell/trust/revoked.json` is refused with
   `This publisher's key was revoked`.
2. A publisher ID in `shell/trust/pinned.json` is accepted with any of its pinned
   fingerprints. With a different key the shell refuses with `Publisher key does not match`.
3. A locally approved publisher ID is accepted with its approved fingerprint. With a
   different key the shell refuses with `Publisher key changed since you approved it`.
   Remove the approval to allow a new key to be approved.
4. An unknown publisher needs first-use approval. The shell displays the publisher
   name, ID, key fingerprint and host origin before it downloads or mounts the pack.
   Choose Approve to save the approval and continue. Cancel refuses the pack with
   `publisher not approved`.

The built-in resources ship with the app. The pin file lists the `couch-coop` publisher and the
revocation file starts empty. The pin file has shape
`{"publishers": {"<id>": {"name": "<name>", "fingerprints": ["<hex>"]}}}`.
The revocation file has shape `{"fingerprints": ["<hex>"]}`. Fingerprints are 64
lowercase hexadecimal digits. The shell build requires valid trust resources.

Local approvals are stored in `user://trust.json` as
`{"version": 1, "publishers": {"<id>": {"name": "<name>", "fingerprint": "<hex>", "approved_unix": 0, "origin": "<origin>"}}}`.
Each entry records the host origin at the time of approval. Trust applies to the
publisher ID and key across origins. The shell replaces the file atomically. If the
file is corrupt, the shell logs one line, loads an empty approval list, and replaces
the file when it saves the next approval.

The Godot editor and debug exports accept `--trust-fingerprint=<hex>` after Godot's
`--`. This in-memory approval applies to any otherwise unknown publisher with that
fingerprint. Desktop tests can pass `--auto-approve-for-test` to select Approve on
the first-use screen. This saves an approval just as pressing the button would.
Release exports ignore both arguments.

## PCK resources

Export a standalone Godot PCK with a version 3 or 4 header at byte zero and an unencrypted,
non-sparse directory. Godot 4.5 and 4.6 write version 3, and Godot 4.7 and later write version 4. Each entry's path and file range must be in bounds. The shell
refuses duplicate paths and encrypted, removal or delta (patch) entries.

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
Supply all required inner manifest fields in `--fields` except `sha256` and `size`, which
the tool fills in. The inner manifest defaults to format 2 when `format` is omitted from
`--fields`. To sign a format-3 manifest, include `"format": 3` and the `presets` array in
`--fields`. The tool checks the PCK directory and uses the local OpenSSL CLI to sign it.
It prints the public key fingerprint and writes `manifest.json` and `<sha256>.pck`
to the output directory. Serve both files under `/client-pack/`.
