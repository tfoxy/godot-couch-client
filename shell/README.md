# Couch Client shell

The shell loads a demo script pack over HTTP and mounts it after checking its signed manifest,
SHA-256 digest, and PCK directory. See the [pack format](../docs/pack-format.md).
The pack sources live in [pack-demo](../pack-demo/). The builds stage the receiver and its native
adapters from the sibling `godot-scenewire` checkout. Set `COUCHCLIENT_SCENEWIRE_ROOT` to use a
different checkout.

Run the commands below from the repository root. Use non-mono Godot 4.5.1.

## Android and desktop check

Build the Linux and Android adapters in Scenewire with `render-stream/scripts/build-rs-core-ext.sh`
and `render-stream/scripts/build-rs-core-ext-android.sh`. The build installs the official Android
templates when the cache is empty. Check the cache beforehand with
`scripts/fetch-android-template.sh --cached-only`.

```sh
scripts/build-android-shell.sh
scripts/check-desktop.sh
```

The build writes `build/shell.apk` and `build/client-pack/manifest.json`. Pass `--debug` to export a
debug APK. The demo is signed with the public test key. The desktop check passes its fingerprint
to the development editor, uses private headless gamescope, and writes its verdict to
`artifacts/shell/desktop-summary.json`. Pass `--bad-sha-only` for the headless hash rejection check.
To serve the demo pack separately, run `scripts/serve-pack.py`.

The release shell has an empty publisher list and ignores the development fingerprint argument.
The Android demo replay through `scripts/check-device.sh` requires publisher trust support.

## Windows export

Build the Windows adapter in Scenewire with `render-stream/scripts/build-rs-core-ext-windows.sh`.
Run `scripts/build-windows-shell.sh` to export to `build/windows/`. The build installs the official
Windows template when the cache is empty. Check the cache beforehand with
`scripts/fetch-windows-template.sh --cached-only`.
