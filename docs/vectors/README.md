# Pack format 2 test vectors

The test-only RSA key pair is public, and no release shell trusts it.

`manifest.json` signs the exact inner bytes in its `manifest` field. `fingerprint.txt`
pins the SHA-256 fingerprint of the public key's DER SubjectPublicKeyInfo. To reproduce
the envelope, generate the fixture PCKs with `scripts/make-pck-fixtures.py <dir>` and
sign `valid.pck` with `fields.json` and `test-only-key.pem`.

`settings.json` supplies the settings field for a valid schema and refusal cases. The vector
runner feeds each schema to the signing CLI and generates signed manifests with the same
schemas to verify the shell's decisions.

`settings-3.json` contains format-3 settings and presets cases. Each named case has
`settings`, `presets`, and the two expected validation results, `validSettings` and
`validPresets`. Preset validation requires a valid format-3 schema. Run
`scripts/test-settings-schema.sh` to exercise both standalone validators against both
settings vector files and compare their results.

## Shared client core

The named cases in `core/settings.json`, `core/metrics.json` and `core/health.json`
exercise the shared Rust core contract in [core/CONTRACT.md](../../core/CONTRACT.md).
Each case is an ordered array of calls, evaluated with a fresh session handle.
A call has a `target` of `free` or `session`, a `method`, its JSON `input`,
and the complete expected JSON response in `expected`. A runner calls the
same interfaces in order and checks the whole response. The earlier
`settings.json` and `settings-3.json` validation cases also apply to the core.
Run `scripts/test-core.sh` to replay these vectors.
