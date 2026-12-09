# Pack format 2 test vectors

The test-only RSA key pair is public, and no release shell trusts it.

`manifest.json` signs the exact inner bytes in its `manifest` field. `fingerprint.txt`
pins the SHA-256 fingerprint of the public key's DER SubjectPublicKeyInfo. To reproduce
the envelope, generate the fixture PCKs with `scripts/make-pck-fixtures.py <dir>` and
sign `valid.pck` with `fields.json` and `test-only-key.pem`.
