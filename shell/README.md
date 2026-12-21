# Couch Client shell

The shell opens on a hosts screen. Select a discovered or saved host, or enter a host address.
The shell mounts the host's client pack after checking its signed manifest, SHA-256 digest, and
PCK directory. See the [pack format](../docs/pack-format.md).
The pack sources live in [pack-demo](../pack-demo/). The builds stage the receiver and its native
adapters from the sibling `godot-scenewire` checkout. Set `COUCHCLIENT_SCENEWIRE_ROOT` to use a
different checkout.

Use `-- --connect=http://host:13337` to start a connection directly. In debug builds,
`--host-origin=<origin>` can select the host when `--connect` is absent, and `--pack-base=<url>`
can fetch the pack from a separate server. `--player-name=<name>` sets the session name in debug
builds while leaving the saved name unchanged. The hosts screen shows the reason when a connection
or session ends. During a session, press Escape on desktop or Back on Android to open the leave
confirmation. The shell restarts to switch to a pack with a different SHA-256 digest.
The restart preserves headless mode. Godot consumes flags such as `--rendering-driver` and
`--resolution`, so those flags are unavailable to the restarted process.

Run the commands below from the repository root. Use non-mono Godot 4.5.1.

## Android and desktop check

Build the Linux and Android adapters in Scenewire with `render-stream/scripts/build-rs-core-ext.sh`
and `render-stream/scripts/build-rs-core-ext-android.sh`. The build installs the official Android
templates when the cache is empty. Check the cache beforehand with
`scripts/fetch-android-template.sh --cached-only`.

Build the shared client core extension with `scripts/build-core-ext.sh` (Linux) and
`scripts/build-core-ext-android.sh`. These builds run cargo offline, so fetch the crates once with
`cargo fetch --locked --manifest-path core/gdext/Cargo.toml`. `scripts/test-core-ext.sh` replays the
core vectors through the Linux extension and builds it first when it is missing.

```sh
scripts/build-android-shell.sh
scripts/check-desktop.sh
```

The build writes `build/shell.apk` and `build/client-pack/manifest.json`. Pass `--debug` to export a
debug APK. The demo is signed with the public test key. The desktop check passes its fingerprint
to the development editor, uses private headless gamescope, and writes its verdict to
`artifacts/shell/desktop-summary.json`. It takes a screenshot at `artifacts/shell/desktop-hosts.png`
after the replay returns to the hosts screen. Pass `--bad-sha-only` for the headless hash rejection check.
To serve the demo pack separately, run `scripts/serve-pack.py`.

The APK carries a debug-stripped copy of the Android adapter. `build/build.json` records the digests
of both copies, the version name and code, the package id and the signer certificate. The header of
`scripts/build-android-shell.sh` lists the environment overrides: the editor binary, the version and
the expected release certificate. Without the release keystore variables, a release build signs with
the editor's debug keystore. Tagged releases are built in CI, as `docs/commit-and-release.md`
describes.

The release shell pins only the `couch-coop` publisher key and ignores the development fingerprint argument.
The Android demo replay through `scripts/check-device.sh` requires publisher trust support.

## Windows export

Build the Windows adapter in Scenewire with `render-stream/scripts/build-rs-core-ext-windows.sh`,
and the core extension with `scripts/build-core-ext-windows.sh`.
Run `scripts/build-windows-shell.sh` to export to `build/windows/`. The build installs the official
Windows template when the cache is empty. Check the cache beforehand with
`scripts/fetch-windows-template.sh --cached-only`.

## Layered session entry

Set `COUCHCLIENT_LAYERED=1` when building a native shell, or pass `--layered` to
`scripts/stage-shell.py` for a separate staged project. Start a fresh process for each client.
The layered entry uses explicit HTTPS origins and keeps saved addresses in `session-hosts.json`.
Legacy discovery advertisements contain HTTP addresses and cannot supply this endpoint.

Build the dedicated web entry with `scripts/build-core-wasm.sh`, then
`mise exec -- pnpm --dir web install --frozen-lockfile` and `mise exec -- pnpm --dir web build`.
The build stages the installed receiver from Scenewire under `receiver/` in `web/dist/`.
Serve this directory from a dedicated HTTPS origin. Keep the legacy application and its service
worker on a separate origin. The development fixture is available at `/fixture.html` under Vite.

Both entries can check the [session offer](../docs/session.md). The stream host must allow
the dedicated web origin on the session and relay routes. The client accepts only the selected
host's seat relay and checks optional artifact sizes and digests on each download.
