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
