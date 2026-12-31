# Couch Client shell

Android and Windows exports and direct staging default to the layered session client.
Select a nearby host or enter its address. The available options are live view, extra
controls and, over HTTPS, prediction. See [layered connections](#layered-session-entry).

## Legacy compatibility

Set `COUCHCLIENT_LAYERED=0` on either native build or pass `--legacy` to `scripts/stage-shell.py`
for the separate legacy client. Launch in a fresh process. The legacy shell opens on a hosts screen. Select a discovered or saved host, or enter a host address.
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

Run the commands below from the repository root. Use non-mono Godot 4.8.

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
COUCHCLIENT_LAYERED=0 scripts/build-android-shell.sh
scripts/check-desktop.sh
```

The legacy build writes `build/shell.apk` and `build/client-pack/manifest.json`. Pass `--debug` to export a
debug APK. The demo is signed with the public test key. The desktop check passes its fingerprint
to the development editor, uses private headless gamescope, and writes its verdict to
`artifacts/shell/desktop-summary.json`. It takes a screenshot at `artifacts/shell/desktop-hosts.png`
after the replay returns to the hosts screen. Pass `--bad-sha-only` for the headless hash rejection check.
To serve the demo pack separately, run `scripts/serve-pack.py`.

The APK carries a debug-stripped copy of the Android adapter. `build/build.json` records the digests
of both copies, the version name and code, the package id and the signer certificate.
A release build runs on [the app's own Godot build](../engine/README.md): the first one compiles it, which
needs Android NDK 29.0.14206865. Set `COUCHCLIENT_ENGINE=official` to export with the official template;
`--debug` does so by default and has no other engine. The header of
`scripts/build-android-shell.sh` lists the environment overrides: the editor binary, the version and
the expected release certificate. Without the release keystore variables, a release build signs with
the editor's debug keystore. Tagged releases are built in CI, as `docs/commit-and-release.md`
describes.

The legacy release shell pins only the `couch-coop` publisher key and ignores the development fingerprint argument.
The Android demo replay through `scripts/check-device.sh` requires a debug APK that carries its
arguments, because the app ignores arguments passed at launch. Build it with
`COUCHCLIENT_LAYERED=0 COUCHCLIENT_ANDROID_ARGS='-- --connect=http://127.0.0.1:8765 --auto-approve-for-test' scripts/build-android-shell.sh --debug`.

## Linux AppImage

Build Godot Couch for x86-64 with the layered client and the official Godot 4.8 template.
Use the same Scenewire checkout for the adapter and the export. Set `COUCHCLIENT_SCENEWIRE_ROOT`
to select a checkout. The adapter needs g++ 12 on Ubuntu 22.04 or Docker elsewhere. The export
uses binutils, desktop-file-utils and squashfs-tools with zstd. It also checks AppStream metadata
when `appstreamcli` is installed.

```sh
scripts/build-core-ext.sh
scripts/build-linux-adapter.sh
scripts/build-linux-shell.sh
scripts/test-linux-shell.sh
```

The build checks the template and the static type-2 runtime (release 20251108) by SHA-256,
downloading them on a cache miss. It rejects dependencies outside the system library list or
above GLIBC 2.35, GLIBCXX 3.4.30 or CXXABI 1.3.13. If your local Scenewire adapter needs newer
symbols, run `scripts/build-linux-adapter.sh` again. The AppImage relies on the system C++
runtime and graphics drivers. It starts in fullscreen with Vulkan Forward+ and Godot's OpenGL
fallback.

Run `build/linux/godot-couch-x86_64.AppImage` directly or add `--appimage-extract-and-run`
where FUSE is unavailable. The test script uses that option in four digest-pinned Docker images
(Ubuntu 22.04, Debian 12, Fedora 43 and Arch Linux) and tests each missing extension separately.
No extra packages are installed in the containers.

Both desktop exports take `COUCHCLIENT_VERSION_NAME`, defaulting to `0.0.0-dev+<short commit>`.
Pass `--headless -- --self-check` to the application to check the main scene, both extensions and
the line breaking data for languages written without spaces.
The JSON result includes the application version. A missing component gives a nonzero exit code.
For a reproducibility check, repeat the Linux build with the same inputs and tools and compare
`appimage_sha256` in `build/linux/build.json`. Only staged Linux scenes get deterministic node IDs.
The build compares their instantiated trees before and after export.

Run `scripts/check-linux-shell.sh` after building to capture the Hosts screen at 1280×800
in private headless gamescope. It checks the fullscreen window and class on Xwayland, then
hides the Vulkan drivers from the app to exercise the OpenGL fallback. It uses gamescopectl,
inotify-tools, ImageMagick, xdotool, xprop and xwininfo. Screenshots and logs go in
`artifacts/linux/`. When the standalone test host and capture fixture used by
`scripts/test-session-native.sh` are available, it also joins a live view over the local relay.
Set `SESSION_HOST_DLL` to the built host DLL and `SESSION_CAPTURE_ROOT` to the directory
containing Scenewire's `capture/` and `fixtures/` to use separately built test inputs.
The runner lists any missing join inputs.

## Windows export

Build the Windows adapter in Scenewire with `render-stream/scripts/build-rs-core-ext-windows.sh`,
and the core extension with `scripts/build-core-ext-windows.sh`.
Run `scripts/build-windows-shell.sh` to export to `build/windows/`. The build installs the official
Windows template when the cache is empty. Check the cache beforehand with
`scripts/fetch-windows-template.sh --cached-only`.

## Local native distribution

With the Linux, Android and Windows extensions and adapters above built from compatible sources,
run `scripts/prepare-native.sh --debug` for a debug APK or omit the argument for a release-mode APK.
The existing Android keystore and certificate checks apply. Check the recorded signer before any
distribution. A local release-mode build may still use a development key.

`build/native/` contains the arm64 APK, Windows x86-64 ZIP, Linux x86-64 AppImage, three build
reports (`android.json`, `windows.json`, `linux.json`) and SHA256SUMS.
Verify with `(cd build/native && sha256sum -c SHA256SUMS)`. Keep the Windows executable, application
resources, DLLs and notices together. The application resource file `shell.pck` belongs to the shell.
Layered builds do not generate, download or mount an executable demo pack. An older legacy build
may have left separately served files in `build/client-pack/`. Distribute only the prepared files.
The Android variants share an application ID. They replace each other on installation.

The release workflow builds the same layered entry, from the Scenewire commit in
`release-dependencies.json`. Local preparation neither changes that dependency nor publishes files.

## Layered session entry

Use a separate process for each client. On **Hosts**, fill in **Host address** and press
**Connect**, pick a host under **On this network**, or use **Scan QR code** if the device has a camera.
Picking a host or scanning its code starts the connection immediately. After the first valid
offer, the host appears under **Saved hosts**. Once the app has a name or a saved host, you can edit
**Player name** and **Join automatically next time** above the saved hosts.

For a private IPv4 address, `192.168.1.5` is short for `http://192.168.1.5:13337`. The same goes
for a VPN address in 100.64.0.0/10, `localhost` and the PC's own name, such as `my-pc`.
For other host names, public addresses and IPv6, enter an HTTPS address such as
`https://game.example:13337`. HTTPS requires a trusted certificate. A failed HTTPS
connection never switches to HTTP.

Check the address before connecting. Anyone on the network may be able to read or change
HTTP traffic. **Unencrypted local connection** appears on HTTP rows, while connecting,
beside the player selection title and in Settings. Automatic join continues through this
warning. The app saves HTTP and HTTPS addresses separately in `session-hosts.json`.
See [discovery and saved hosts](../docs/discovery.md) for the accepted addresses.

### Choose a player

Enter a name and press **Join**, or pick a player to share their screen. If their row
disappears while you pick it or their place changes, the app tries their name once.
**Host** marks the host's player. A count appears when two or more devices share a screen.
A disabled row explains why that player is unavailable. The list updates once a second and
keeps your draft name and focus. Your draft name and automatic join choice survive an
unreadable list, a visit to Settings or a switch to another app. **Cancel** discards unsent
edits from player selection and keeps changes you made in Settings.
If a visible, focused player moves out of view, the list scrolls to follow.
If you scroll away yourself, the first press of **A** or **Enter** brings the focused control
back into view. Press again to activate it. If the list cannot be read, press **Try again**.

**Cancel** sits just below **Join**, above the player list. When a host only allows listed
players, **Cancel** follows the list, with **Join automatically next time** below it.
Older hosts show just the name form. If a host supplies
an empty list, the app uses your saved name or asks for one if you have none. The app remembers
the name you enter or pick, up to 256 UTF-8 bytes. It trims spaces around a name you type
and keeps a listed name exactly as the host supplied it, including spaces around it.
On upgrade it copies a custom name from the legacy client once, leaving the field blank
for the device default. The two clients then keep separate names.

With **Join automatically next time** on and a name saved, the app joins by name as soon as
the chosen host offers a session. **Cancel** or Android Back on player selection returns to
**Hosts**. **Leave** also returns there. Automatic join waits for you to choose a host again.
If the host does not recognize the name, the app shows the reason above player selection.

### Settings and reconnecting

Open Settings from any screen to change this device's join preferences, display or sound.
Settings reopens at the same section, row and scroll position. The app remembers separate
positions for device settings outside play and settings during play at the current host.
The app uses the highest supported layer within your preferences. Turn off **Extra controls**
for live view alone. **Local prediction** requires extra controls and HTTPS. If prediction
fails, the app can continue with extra controls. If those fail, it uses live view. Changing
the layer takes effect when Settings closes. If you already chose a player, the app reconnects
with that choice, even while waiting for the first picture. If you were still choosing, you
return to player selection. Turning on automatic join there applies to the next host you pick.

If the connection drops, the last picture stays on screen and the app stops sending input.
Any unanswered **Leave** question closes.
After half a second it dims the picture and shows **Reconnecting…** and **Leave**. The app
tries the same player first, then the name used to join. If neither works, choose a player
again. If you picked a seat during play, the app requests only that seat and returns to
player selection if it is unavailable. If the host reports that access is off, the app checks
every two seconds and continues when access returns.

After 30 seconds without an answer, **Try again** on **Hosts** retries the same host and keeps
any seat you picked, even if you need to try again from connection help. Picking a host afresh
clears that seat. The 30-second count pauses when the host reports progress or describes the
stream. The app shows the host's progress and allows up to 120 seconds from the start of that
attempt for the stream description, then 30 seconds for the first picture. If the connection
drops again before that picture, the count resumes with the time left.

### Connection help

When a host does not answer, the client shows the likely cause and one next step. For a host on
another network it does so about 3 s after the player chooses it, while the attempt goes on. See
[when a host does not answer](../docs/discovery.md#when-a-host-does-not-answer). The check needs
the core extension; without it, a cause comes from the request alone.
`scripts/test-session-boundary.sh` runs its tests, `tests/connection_test.gd`, on a fake clock,
probe and resolver.

### Joint session suite

Set `COUCHCLIENT_SESSION_HOST_ROOT` to the standalone session host checkout and
`COUCHCLIENT_SCENEWIRE_ROOT` to the matching receiver checkout. Build the native receiver
adapter and capture fixture first. The web checks need Chromium and an up interface
with a private IPv4 address in 10/8, 172.16/12 or 192.168/16. The web fixture listens on
that interface for the HTTP checks. Use a trusted test network.

Run `scripts/test-session.sh --through C` for live view or `--through B` to include
local movement. Both clients run HTTPS at 1280×720, 2400×1080 and 1080×2400, plus
HTTP at 1280×720. The suite checks explicit Join, balanced input, relay URLs and
zero pack requests. It also checks that the browser shows guidance without local
network permission and that no requests reach the host in that attempt.

Keep the host predictor enabled for B. The runner reads both raw offers on one port,
requiring A over HTTPS and excluding A over HTTP. HTTP legs require zero predictor
requests at the host. Every `--through` target runs the mixed-layer checks, so set
`SESSION_PREDICTOR_WASM` and `SESSION_PREDICTOR_REPLAY` to the matching guest and
replay JSON paths. Run `scripts/test-session.sh --through A` for the final HTTPS
prediction checks.

As a negative check, `scripts/test-session-web.sh --http-unbound` starts the host
on loopback only and targets the private address with permission granted. Expect a
nonzero exit with `Check host failed before Join` and zero host requests.

### Sound check

`scripts/test-session-native.sh`, which the joint suite runs, ends with
`tests/session_sound.py`. The session host above offers no sound, so a stub in
that script serves the offer and the control records and points the stream at
Scenewire's live host and its test tone. The staged app must play the tone while
Sound is on and nothing after it is turned off. With the WebTransport UDP port
closed, with a host that offers no WebTransport and with an `https` host, the
picture plays over the relay, and the tone and the sound's files must come over it
too, for the `https` host over `wss` and `https`. That host has a test authority
and a server certificate that it signs: the track refuses a certificate that is
its own authority (`CA:TRUE`) as a server's, which Godot accepts. Each case has its
own process, stub and live host, and they run at the same time.

Besides `gamescope`, it needs in `COUCHCLIENT_SCENEWIRE_ROOT`:

* a receiver adapter that has `RsAudioTrack` with `open_websocket`;
* `capture/build/rs_live_host` and `capture/build/librender_stream_net.so`.

The app runs with Godot's dummy audio driver, so nothing is heard. The evidence
directory gets pictures of the panel with Sound off, on, and on with a reason.

## Dedicated web site

Run `scripts/prepare-web.sh` from the repository root. It builds the shared core and receiver and
prepares `build/web/` locally. Use `--from-dist` only to restage an already verified production build.
The staging check rejects unexpected files, including development fixtures and service workers.
It checks the receiver Wasm against the build manifest.

The site ships `/licenses.txt`, the licence texts of everything it distributes. The web build writes
it to `web/public/` with `scripts/third-party-licenses.py --web`, which reads:

- the Scenewire checkout (`COUCHCLIENT_SCENEWIRE_ROOT`, default `../godot-scenewire`);
- the installed npm packages and the Rust crates of the Wasm modules;
- the Emscripten install of the receiver build (`EMSDK_DIR`, default
  `~/.cache/godot-render-stream/emsdk`). The notices need it even when that build reuses a cached
  transcoder.

A component without a licence text fails the build. Staging requires the file and the entry page's
`rel="license"` link.

Serve this directory at the root of a dedicated HTTPS origin with a valid certificate. Keep it
separate from stream hosts, the legacy bootstrap and its service worker. Apply the response policy
in `web/deploy/_headers` to every path, translating it to server configuration if needed. Serve JS
as JavaScript and Wasm as `application/wasm`. Return an error for missing assets. Do not route them
to the index or inject hosting scripts. Replace the whole site together to keep worker and core
versions aligned. Retain the previous complete site for rollback.

Configure the host to allow the site's exact HTTPS origin for the offer, control and seat relay
on both transports. In Chromium, grant local network access to connect to a private IPv4
host over HTTP. The page stays on HTTPS. The same address and prediction limits as the
native client apply. Firefox and WebKit block these HTTP connections. Use an HTTPS host
or the native client there.

A link such as `https://client.example/#host=https://game.example:13337` fills in the host address
and clears the fragment. Only **Check host** starts the connection. Before enabling QR links, check
a fresh browser against a test host, confirm that scripts and workers come from the site, and try
all available layers. A readable missing offer directs the player to the previous client. The
layered entry never opens host application code automatically.

### Upload to Cloudflare Pages

```sh
scripts/deploy-web.sh --dry-run   # check build/web and list what an upload would retain
scripts/deploy-web.sh             # upload to the godot-couch Pages project, branch main
```

An upload needs `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` in the environment; a dry run
needs neither. The script runs a pinned Wrangler through `npx` and records the checked-out commit,
so upload from the checkout that built the site.

Pages serves only the files of the latest upload, but a tab opened earlier still loads the previous
release's hashed files. The script reads the live worker's inventory and also uploads each live
`/assets/` and `/receiver/` file that the new site lacks, after checking its SHA-256. When it retains
any, the live `/licenses.txt` goes up as `/licenses-previous.txt`. `build/web/` and the new worker's
inventory stay unchanged.

Only the previous release is retained, so the next upload drops older files. Uploading the release
that is already live would drop the retained files too, so it is refused. A release is the worker's
version, which covers the files and `_headers`: a change to the worker's code alone counts as the
same release.

Nothing is uploaded when `build/web/` differs from its worker inventory, a retained file fails its
digest, a path has different contents in the two releases, or the live site already runs this
release, is unreachable or runs a recovery worker. `--no-retain` uploads without reading the live
site. The script refuses a
`--recovery` build, which has no inventory to check; upload that one with Wrangler directly.
