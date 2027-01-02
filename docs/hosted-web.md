# Serve the web client from a session host

Serve this build at the root of the host that implements the [session protocol](session.md).
The page connects to its own origin, including the port. It works with an HTTP address or
`.local` name on the home network, or with HTTPS directly or through a tunnel. Forward the
session routes, stream resources and WebSocket upgrades through the same public origin.

The page opens player selection. A link such as `http://game.local:13337/?name=Alex` fills in
the name. Otherwise the page uses the last name saved on this origin. The player chooses
each time, even with an empty list. A dropped connection resumes the chosen session.
HTTP supports live view and profile controls. Local prediction requires HTTPS.

## Build

The client source can be unpacked without Git metadata or generated files. Set
`COUCHCLIENT_SCENEWIRE_ROOT` to the absolute path of a compatible Scenewire Git checkout
(default `../godot-scenewire` beside the main client checkout). Scenewire's build reads
its own Git revision and Rust tree IDs and writes its Cargo and transcoder caches there.

On Linux, install Bash, Git, GNU coreutils, gzip, and the following dependencies.

- Use the Python, Node.js, pnpm and Binaryen versions in `mise.toml` (including
  `wasm-opt` 123). With mise, trust the verified project configuration and run
  `mise install`. Without mise, put the tools on PATH.
- Install Rust stable with rustup, the standard library documentation for the licence
  notices, the `wasm32-unknown-unknown` target and `wasm-bindgen-cli` 0.2.129.
- Install and activate Emscripten 4.0.11 in `EMSDK_DIR` (default
  `~/.cache/godot-render-stream/emsdk`). The receiver compiles the Basis transcoder
  with this SDK. The notices also read its licence files.

From the client root with the tools on PATH, fetch the dependencies once.

```sh
export COUCHCLIENT_SCENEWIRE_ROOT=/path/to/godot-scenewire
pnpm --dir web install --frozen-lockfile
pnpm --dir "$COUCHCLIENT_SCENEWIRE_ROOT" install --frozen-lockfile
cargo fetch --locked --manifest-path core/wasm/Cargo.toml
cargo fetch --locked --manifest-path "$COUCHCLIENT_SCENEWIRE_ROOT/render-stream/web/gsw-rs/Cargo.toml"
```

Build into an empty or new folder, or replace a previously checked build.

```sh
scripts/build-hosted-web.sh build/hosted
scripts/build-hosted-web.sh build/branded --name 'Living Room' --icons /path/to/icons
python3 scripts/prepare-web.py --check-hosted build/hosted
```

The builder runs the check before installing the output. The last command repeats it
independently. It checks the file list, entry, manifest, receiver version and Wasm digest,
and excludes the address page, scanner and QR decoder. The build uses its own staging
directory and leaves the dedicated site's deployment alone.

`--name` sets the title and both installed app names. `--icons` takes a folder of square
PNG files named `icon-180.png`, `icon-192.png` and `icon-512.png` at those pixel sizes.
Both options are independent. The defaults are Couch Client and its icons.

## Serve

Ship the whole folder together. Beside the English files it holds one
`offline-<language>.html` and one `assets/texts-<language>-*.js` for each other language: a host
that checks an exact list of files includes them. Keep `licenses.txt` and its link. There are no static
`*.json` files. The receiver reads JSON from `/receiver/<hash>/build.txt`. Dynamic session
routes such as `/client/session/offer.json` still have their usual names.

| Request | Content-Type | Cache-Control |
| --- | --- | --- |
| `/`, `/index.html`, `/offline.html`, `/offline-<language>.html` | `text/html; charset=utf-8` | `no-store` |
| `/sw.js` | `text/javascript; charset=utf-8` | `no-cache` |
| `/manifest.webmanifest` | `application/manifest+json` | `no-cache` |
| `/icons/*.png` | `image/png` | `no-cache` |
| `/licenses.txt`, `/headers.txt` | `text/plain; charset=utf-8` | `no-cache` |
| `/assets/*`, `/receiver/<hash>/*` | By suffix below | `public, max-age=31536000, immutable` |

Use `text/javascript` for `.js` (including module workers), `text/css` for `.css`,
`application/wasm` for `.wasm` and `application/json` for `build.txt`. Only the two
versioned folders can be cached indefinitely. Keep the files under their original paths.

Apply the lines in `headers.txt` as HTTP response headers to the page and static files,
replacing its default Cache-Control with the value above for each route. The policy
allows WebSockets over HTTP and HTTPS, requires same-origin scripts and disables the camera.
Serve HTTP as HTTP. A host can add meta elements to `index.html` on each request and
supply its own icons at the three paths above. Keep `offline.html` and every
`offline-<language>.html` static: send the exact bytes of the file, add nothing per request
and do not count the request as a visit. The service worker fetches these pages, not a player.

Route the host's own endpoints first, including any older page offered via `otherPage`.
For an unknown extensionless page path, serve `index.html` with the same headers as `/`.
Return an error for missing files, including missing assets and receiver files.

## Installed pages

Keep the manifest ID, scope and start URL at `/`. Serve `/sw.js` directly at the root.
On HTTPS it takes over from the previous worker, removes caches named `couchcoop-*`
and stores only `/offline.html`. It uses that page when a navigation cannot reach the host.
A page in another language than English registers `/sw.js?lang=<language>`: serve the same file
with and without the query. The worker then fetches `/offline-<language>.html`, or `/offline.html`
if that answers with an error, and stores the result under `/offline.html`.
It passes through HTTP errors and leaves scripts, icons and session requests to the browser.
On HTTP the page skips service worker registration.
An icon added to the Home Screen opens only this host, at the address it was added from, and on iOS its
storage is separate from the browser's.

## Browser test

Run `scripts/test-hosted-web.sh` on Linux with the build dependencies above, OpenSSL,
gamescope and Playwright's Chrome for Testing, Firefox and WebKit browsers installed.
It uses the same capture extension, Godot 4.5.1 template and scripted host as
`scripts/test-session-web.sh`. Set `COUCHCLIENT_SESSION_HOST_ROOT` to the host checkout
and `SESSION_HOST_DLL` to reuse its built fixture.

A loopback proxy maps `game.local` for the test browsers only. Each browser joins over
HTTP and HTTPS, uses a profile action, recovers the picture after a disconnect and falls
back to live view for a profile with a wrong digest. HTTPS also exercises replacement of
the previous service worker and navigation while the host is unreachable.
