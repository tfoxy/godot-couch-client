# Session v1

A session plays a render stream. Session, profile schema, predictor ABI and
render stream have independent versions. The shell owns HTTP,
sockets, receiver submission, artifact loading and resource cleanup. The
[shared core](../core/CONTRACT.md) selects layers and drives control messages.
[Executable examples](vectors/session/v1.json) use one handle per case.

## Dedicated web entry

Run `scripts/prepare-web.sh` and serve the complete `build/web/` tree with its
`_headers` policy at the root of a dedicated HTTPS origin. Keep the stream host
and any legacy service worker on separate origins. Use `--from-dist` to stage
an existing production `web/dist/` build. On upgrade or rollback, keep serving
the previous release's hashed `/assets/` files and its entire
`/receiver/<version>/` directory for as long as its tabs may stay open.
Browsers without service worker support can request these files for the first
time after the switch.

On the first visit, enter an HTTPS address or one that
[plain HTTP takes](#transport-and-host-identity) and press **Connect**. For example,
`192.168.1.5` selects `http://192.168.1.5:13337`. Include the port if the host
uses a different one, as in `192.168.1.5:13338`. A home network address, a
Tailscale address such as `100.86.76.72` and `localhost` work without HTTPS. Host
names and other addresses require HTTPS. Opening a link such as `https://client.example/#host=192.168.1.5`
fills the editable field and clears the fragment. It waits for **Connect**.
Such a link can also be [pasted into the address box](#pasted-join-links).

After a usable offer the client remembers up to 20 host origins and their last
use in local storage. HTTP and HTTPS entries stay separate. **Forget** removes
an entry. Selecting a saved host starts the connection immediately. With a
saved name or host, **Hosts** also shows the editable player name and **Join
automatically next time** above the saved hosts.

On a device with a camera, **Scan QR code** is the main action of the hosts
screen. The browser asks for the camera only after it is pressed. The camera
and the decoder run only while the scanner is open, and Cancel, Back, Escape,
a hidden page and leaving the page all close it. The first [join
link](#pasted-join-links) that names a host closes the camera, fills the
address and connects, just like selecting a saved host. Any other code
raises a warning for 3 seconds and scanning goes on. A PC's name over HTTP,
`.local` or of one label, works only in the native client or on the host's own
page.

WebKit and Firefox block an HTTP host from this HTTPS page. When a scanned link
names one, or a [check of one fails](#a-failed-check), those browsers show
**Open the game's page**, which goes to that host's own origin. No other site
is opened. The site's
`Permissions-Policy` allows the camera to itself only, and the service worker
caches the decoder with the other files, so scanning works offline.

**Connect** fetches the offer. For HTTP, allow local network access in
the browser when prompted. The host must allow the exact HTTPS origin of
the client. HTTP hosts are marked **Not encrypted** in the list. The client
shows **Unencrypted local connection** while joining and in Settings. Others
on the network can read or change this traffic. Live view and extra controls
are available over HTTP. Local prediction requires HTTPS.

### Choosing a player

With **Join automatically next time** on and a saved name, a usable offer
starts a join by name immediately, even over HTTP. Otherwise **Choose a
player** replaces **Hosts**. A host without [player selection](#player-selection)
gets the name form alone. Enter a name and press **Join**.

When the host lists players, pick a row to join by `playerId` and remember
that player's name. Picking a player already in use shares their screen.
Rows identify the host, show a device count from two devices up and give the
reason for a disabled choice when supplied. If the host allows name entry,
the name field, automatic join option, **Join** and **Cancel** sit above
the list in that order. Otherwise **Cancel** and the automatic join option
follow the list. An empty first list uses a saved name right away or asks
for one if missing.

The list refreshes once a second, preserving typed text, focus and scroll
position. A focused row stays in view when the host reorders the list. If
you scroll it out of view, the first press of Enter or the gamepad's confirm
button reveals it. Press again to choose it.

If a picked player has left, the client tries the name on the row.
If the host does not recognise that name, the client explains why
above the refreshed selection. An unreadable list offers **Try again**.
**Cancel**, Back or Escape stops the
refresh and returns focus to the chosen host or the address field.

The same **Settings** panel opens from **Hosts**, **Choose a player**,
the reconnecting picture and the live view. **Controls** starts with
**Player name**, **Join automatically next time**, **Extra controls** and
**Local prediction** on builds that support both [layers](#offer).
Turning off **Extra controls** disables **Local prediction**.

Before play, **Display** and **Controls** show choices stored on this device
for the next session. The panel omits host settings and live readings.
**Close** returns focus to the settings button. During play, **Resume**
returns to the picture. Reopening the panel restores the last row and
scroll position. Opening it outside play leaves the host's saved place intact.
The page can still join when storage is unavailable. **Leave**
returns to **Hosts**. Automatic joining waits for the next host choice.

### The way back

If the connection drops or the host reloads, the web client immediately
requests a fresh offer from the same origin. It keeps the last picture
visible without sending input until the replacement has drawn. After 0.5 s
the picture dims behind **Reconnecting…** and **Leave**. A
[`presentation` close](#control) allows 4 s before showing that message.
The same delay applies when the receiver reports a new picture size
before the host's control message arrives.
The web client replaces a kept picture only when the new one has its images,
or 2 s after its first draw, and reports `submitted` at that swap.

The web client keeps up to 128 MiB of the joined host's resource files in
memory, each checked against its hash. The receiver that replaces one, after
a change of shape, a reconnection or a seat change, does not request them
again. Leaving, joining another host and the end of the session free them.

A connection lost after the host assigned a stream, but before its first
picture, comes back the same way in both clients. There is no picture to keep,
so **Reconnecting…** shows at once. A connection lost before that assignment
ends the join, and so does a first picture that misses its limit. The fifth
loss in a row on the way back ends the join too: such a host answers, so the
30 s limit below would never run out.

The client tries the last `playerId` when available, then the player's name
if the ID is stale, then player selection if the name is refused. A
[seat chosen during play](#choices-and-selections) takes precedence even if
the switch was interrupted. The client requests only that `seatId`. A refusal
or fallback to live view returns to player selection. For
[`name-unknown` and `place-taken`](#refusals) the client says that the
selected seat is unavailable. Otherwise it shows the reason.

Retries wait 0.5 s, then 1 s, then 2 s each. After 30 s without an answer
the client returns to **Hosts** with **Try again**. A `progress` or `stream`
record switches the attempt to the [control deadlines](#control). Progress
appears over the last picture. If that attempt drops, a fresh 30 s wait
begins. **Leave** stops recovery.
For an [access refusal](#refusals) (`access-off`), the client explains
the restriction and asks again every 2 s until access returns. A failed check
or a layer change keeps the pending player choice. An unsupported
picture offers **Try again**. An unknown refusal shows the host's text.

### A failed check

When a check gets no answer from the host, the page names the likeliest cause
and the next step, in the words of the
[native client](discovery.md#when-a-host-does-not-answer). A page cannot tell a
refused connection from a dropped one or a TLS failure, so no cause is stated
as certain. A host that answers with something else keeps its own message. Once
its reply has started, one that runs out of time says that the host took too
long, and one that breaks off says that the reply was incomplete. The first of
these that applies to a host that sent no reply is shown:

| Evidence | What the page says |
| --- | --- |
| WebKit or Firefox, and an HTTP host | The browser can't connect from here. **Open the game's page** |
| The browser reports local network access as denied, and the host is not a public IP address | The browser blocks the home network. Allow it in the site's settings |
| The host is in 10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16, and none of the device's known addresses shares its first three numbers | Probably a different Wi-Fi. Both addresses, with the number that differs |
| One of them does | The firewall, then whether the game is open |
| The host is in 100.64.0.0/10, which VPNs such as Tailscale hand out | Whether the game is open, then the firewall. Such a host need not be on the device's Wi-Fi, so it is not asked for |
| Anything else | The same Wi-Fi, whether the game is open, then the firewall |

In the last three rows, while the browser reports local network access as
undecided, the first check is: "If your browser asks about your local network,
allow it." A public IP address never gets it. Public means an IPv4 address
outside 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10
and 127.0.0.0/8, or an IPv6 address in 2000::/3. A host name does not show its
address, so it is treated as local.

A browser shows its own local addresses only to a page that may use the camera.
While the scanner's picture is live, the client asks for them once, through a
WebRTC connection with no ICE server, within 1 s. It contacts nothing. It keeps
the private IPv4 addresses (10.0.0.0/8, 172.16.0.0/12 and 192.168.0.0/16) in
memory for this visit, or until the device goes offline, and never stores, sends or logs
them. A browser that reveals only mDNS names leaves the address unknown. With
several addresses the page shows a 192.168 one before a 10 one, and a 10 one
before a 172 one.

**Try again** repeats the check. **Copy report** puts the shown cause, advice
and addresses, the port and the scheme on the clipboard. It holds no player or
host name: a named host appears as "a host name". It holds no page history. On
Android, the page also offers the app.

### Installation and updates

After a successful first visit, the browser can install Couch Client as a
standalone app. During installation the service worker verifies every listed
client file against its staged SHA-256 digest before caching the release.
It requests the entry page at `/` because Cloudflare Pages redirects
`/index.html` to `/`. The release version covers both the file inventory and
`_headers`, so a change to response headers alone triggers an update.

On activation, the worker takes control of open client windows without
reloading them, including the first tab that installed it. The hosts screen
can then open offline at `/`, including links with a query or fragment.
The worker leaves host traffic alone. Checking a host and playing still
require a reachable host.

A downloaded release offers **Update** on the hosts screen. Close other client
tabs and windows before selecting it. The client reloads after activation and
never forces a reload during play. A failed download leaves the previous release
in place.

The worker serves the cached page at `/` without waiting for other files.
If a cache lookup fails or misses, the worker requests that file from the
site. It preserves the original query string for the page and checks the
downloaded bytes against the installed digest for other listed files.
Only installation writes to the cache. If the cache is lost while the worker
remains installed, offline use resumes with the next successful installation.

Browsers normally evict an entire origin, but in the rare case that a
downloaded update loses a single file before activation, the app may fail to
open offline until the site is reachable again.

Each production entry uses `/receiver/<version>/`, where the version is the
SHA-256 digest of the sorted receiver file names and their SHA-256 digests.
This lets a new page load its own receiver while the previous worker still
controls the tab.

To roll back, serve the previous complete staged tree. To retire a broken
installation, stage a working build with `scripts/prepare-web.sh --recovery`.
Once activated, its replacement `/sw.js` removes only Couch Client site caches
and unregisters itself. Serve a regular staged build to restore offline use.

Run `scripts/test-session-web.sh --distribution-only` with a production
`web/dist/` and local Playwright Chromium. It uses loopback HTTPS and temporary
profiles to check installation, offline restart, saved links, cache contents,
eviction, updates, rollback and recovery. It also checks a legacy worker on
another origin. The local network check needs a private non-loopback IPv4
address on the test machine. It serves an HTTP offer there and tests browser
permission from a client origin classified as public, including a cached page.
The default runner adds a session against the standalone fixture.

## Transport and host identity

A host address selects one transport for the whole attempt. Offer, artifacts,
control, stream and resources use that scheme and authority, except the stream
and resources of an attempt that connects over [WebTransport](#webtransport).
Reject redirects.
Automatic reconnect and seat changes reuse the exact origin. A failed HTTPS
connection is never retried over HTTP. [Pairing](#pairing) adds the native app's
certificate-pinned HTTPS/WSS path and remembered-host rules.

| Entered origin | Accepted hosts | Highest layer |
| --- | --- | --- |
| `https://` | Any valid host with a trusted certificate | A |
| `http://` | A canonical dotted-quad IPv4 literal in 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 or 100.64.0.0/10, or 127.0.0.1. `localhost` is taken as 127.0.0.1. The native client also [looks up a PC's name](#names-of-the-pc) | B |

Other host names and addresses, IPv6 literals and nonstandard IPv4 spellings are
refused over HTTP. An address typed without a scheme is HTTP on port 13337 by
default and must meet the same rule. Other addresses need `https://`.
[Origin vectors](vectors/session/origins.json) cover both clients.

100.64.0.0/10 is the range that Tailscale and some other VPNs hand out. VPNs that
use addresses which look public, such as 25.x or 26.x, are refused by both
clients. The page at the host's own address serves them.

`localhost` in any letter case, on its own or with a port, becomes 127.0.0.1
before the check, so it is saved and shown as `http://127.0.0.1:13337`.
`https://localhost` stays a name, which its certificate needs.

### Names of the PC

The native client takes the PC's name where it takes an address: a name of one
label, such as `my-pc` or `http://my-pc:13337`, or one ending in `.local`. It asks
the system's resolver for one IPv4 address, waits at most 3 s, and passes that
address and the port through the check above. The host is asked and saved by the
address, never by the name. A name that resolves to a refused address gets
**That name was not found on this network**.

The system decides which names resolve. A name of one label usually depends on the
router or a VPN naming its devices. Whether Android resolves one is not known.

A name of one label has 1 to 63 letters, digits, marks, hyphens or underscores, at
least one of them a letter, and is not `0x` followed by hexadecimal digits, which
is another spelling of an address. A name that the player types in the address
box is looked up with or without `http://`. A scanned code needs `http://` in
front of a name of one label: a code that is one bare word, `localhost` included,
is no join link and starts no lookup. A bare `.local` name in a code is looked up.
The `names` in the [link vectors](vectors/session/links.json) cover typed names.

A page cannot resolve a name, so the web client refuses both kinds.

A web page served by the game host itself uses only the page's own
`location.origin`, including its scheme and port. This needs no address
entry and works with HTTP names such as `game.local`. The scheme still
sets the layer limit. On pages without Web Crypto the client checks the
profile digest with the receiver's JavaScript SHA-256 implementation.

HTTP does not authenticate the host or protect traffic from others on the same
network. They can read or change the player name, picture, input, settings and data
profile. Label it as an unencrypted local connection before join. The client
still enforces every size, schema and relay check. With [host shaders](#host-shaders)
the picture's shader code also comes from the host, and someone on the network
could replace it. Resource digests detect corruption only, since the stream names them.

The predictor is host-supplied code, and its digest comes from the offer. Over
HTTP neither has a verified source, so the client does not advertise `prediction`
or request the predictor. The host omits layer A from an HTTP offer, returns 404 for the
predictor and refuses an A join. Layers C and B carry data only.

HTTP and HTTPS origins are separate saved hosts with separate resource caches, even
on one machine. Never replace one with the other. Discovery is unauthenticated and
only suggests an HTTP address. The player selects a host before any request.

The host decides which peers and which `Host` values it accepts over HTTP. It must
accept the addresses that the clients take. Browser requests also need the
exact configured client origin on both transports. The relay admits that origin over
HTTP under the same rule. Its unguessable route, issued on an admitted control
connection, remains the credential for each stream and resource request.

The dedicated web client is an HTTPS page. Chromium permits its window to reach
a private IPv4 literal, a 100.64.0.0/10 address, 127.0.0.1 or `localhost` over HTTP
and WebSocket after the player grants local network access, and blocks a public
address as mixed content (observed in Chromium 148). Dedicated workers
cannot fetch such an address, so host requests stay in the window. A page the
host serves itself has the host's origin and needs no permission, so it fetches
resource files in workers, as the client does from an HTTPS host. While the
permission is undecided, a request may be waiting for the player's answer: the
client asks the player to allow access and waits up to 60 seconds. The usual
15-second limit starts when the player answers or the host responds. If the
request that waited fails although the player allowed access, the client sends it
once more. WebKit and
Firefox block these requests. Use an HTTPS host address, the native client or the
game's own address there.

### Pasted join links

The web address box and the layered native Hosts screen also take a whole join
link, such as `https://client.example/#host=http://192.168.1.5:13337`. The text
is trimmed. If it is an `http://` or `https://` URL containing `#host=`, the
entered address is everything after the first `#host=`, taken literally with no
decoding. Any other text is the entered address as it is. The result must pass
the same check as a typed address, so a link inside a link is refused. The
site in the link is never contacted or checked.

Once **Connect** accepts the address, the box shows the resulting origin in
place of the link. A refused link stays in the box and gets the message a
refused address gets.

In the native box, an entered address that is a [name of the PC](#names-of-the-pc)
is then looked up, and the box shows the origin it resolved to.

This applies only to text the player enters in those boxes. Saved hosts,
discovery and the fragment the web page opens with take addresses only.
[Link vectors](vectors/session/links.json) cover both clients.

Both clients also have a reader for a scanned join link:
`HostOrigin.scanned_address` in the native client and `scannedAddress` in the web
client. The native scanner reads every form below, and so does the native address
box for text with a scheme. The web client's address box reads neither a site
link, a PC's name nor a link with a list of addresses.
[Scan link vectors](vectors/session/scan-links.json) cover both readers. The
[pairing QR forms](#pairing-qr-links) extend these forms with a fingerprint
and join secret.

| Text | What it names |
| --- | --- |
| `http://192.168.1.5:13337/` | The host's own page, or any other accepted address |
| `https://name.example:13337/` | An HTTPS host |
| `https://client.example/#host=http://192.168.1.5:13337` | The address after `#host=`, as above |
| `https://site.example/?h=192.168.1.5:13337&f=abc` | The address or origin in `h` |
| `http://some-pc.local:13337/`, `http://my-pc:13337/` | A [name of the PC](#names-of-the-pc) to resolve |
| `http://192.168.1.5:13337/#a=10.0.0.3` | The address in front, and [other addresses](#other-addresses-in-a-link) of the same game |

An `#host=` value wins over `h`. A link without `#host=` must have exactly one
`h`, and its other query keys are ignored. The `h` value is percent-decoded once
and read as UTF-8. It is refused if an escape is not two hexadecimal digits, if
the bytes are not well-formed UTF-8, or if the result has a space, a control or
direction character or U+FFFD. The link's site is never contacted or checked.

The address from any form passes the same check as a typed address. An HTTP
address whose host is a [name of the PC](#names-of-the-pc) is the one exception.
The native reader returns the name and port, and the caller resolves the name and
passes the resulting address and port through the same check. A page cannot
resolve a name, so the web reader reports such a link as one it cannot use.
Neither reader contacts or resolves anything.

Text longer than 2048 characters is refused, and so is text with a control or
direction character or U+FFFD inside it. A scanner that builds text from bytes
must refuse a NUL byte itself, because a string ends there.

#### Other addresses in a link

A PC can have several network adapters, and a code can name the wrong one. A
plain `http://` link, one that is the game's own address rather than a `#host=`
or `h` link to it, may therefore end in `#a=` and one to three more IPv4
addresses of the same game, separated by commas, as in
`http://192.168.1.5:13337/#a=10.0.0.3,172.16.0.4`. Each is a home network's
address: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 or 127.0.0.1,
not 100.64.0.0/10 or `localhost`. Each takes the link's port. Repeated addresses
and the one in
front count once. A list with anything else in it, or with more than three other
addresses, is ignored as a whole, and the link reads as it does without it.

An address in front in 100.64.0.0/10 is one HTTP allows, so it stays first and the
list follows it. The address in front may also be one that HTTP does not allow,
such as a VPN's 25.x address. With a valid list, such a well-formed IPv4 address is dropped:
the list's first address takes its place, and the dropped one is never
contacted, shown or saved. Without a valid list the link is refused. Anything
else in front that is refused, such as a name, a port out of range or an IPv6
address, is refused with a list too.

Both readers give the other addresses as origins, in `others`, beside the origin
or the name.

The native client picks one address before its first request. It opens a plain
TCP connection to all of them at once, sends nothing, and closes them, for at
most 2 s from the player's choice. The first address wins when it opens within
300 ms, else the first to open. A resolved name is the first address. With
none open it goes on with the first one and its
[connection check](discovery.md), whose deadlines still count from the choice.
The offer is asked of that one address, and only that one is saved; a reconnect
and a return to the app go to it. A return that ends the race itself races the
list again, and so does Try again after an attempt that got no offer. A build
without the layered session client asks only the address in front.

The web client uses the same 300 ms preference and 2 s limit for a scanned
list. The race and fallback deadlines run from the choice, once the page has
loaded. A page cannot open a plain TCP connection, so it asks all the addresses
at once for an offer, a request that changes nothing on the host. An address
counts as open if the core accepts its offer or says a seat choice is needed.
The browser can require a separate permission for loopback, so a mixed list
skips loopback during the race. It remains available as a button or, if in
front, as the fallback. Where the browser blocks the unencrypted host, the
scanner makes no request.

While local network permission is undecided, the web client waits up to 60 s.
Allow starts the probes and both timers anew. If an offer gets through while
permission is still undecided, the address in front has 300 ms from that
answer. If all probes fail while undecided, the client waits up to 1 s for a
late grant. On refusal, prompt expiry or failures with no late grant, the
client shows the front host's own message if it replied, or the connection
explanation if it did not. If the client skipped a loopback address in front,
it checks that address instead, unless the 60 s expired. Its time counts
from the refusal or the last probe's failure.

The web client checks the winner with a fresh offer request and saves only
that address. If the 2 s race has no winner, it checks the front address
in the time left from the choice or grant. **Try again** and **Connect** repeat
the race until a check gets an offer or the player picks an address.
After a failed check the other addresses appear as buttons, such as
"Try 10.0.0.3", the address in front first and then the list's order, except
where the browser blocks the host. A button and its retries check only that
address. Editing the address box or choosing a saved host drops the list.

## Encoding and limits

Each offer and each control text message is one UTF-8 JSON object, at most
16,384 bytes including whitespace. Reject invalid UTF-8 before calling the
core. Pass the original text without parsing or trimming. At most eight nested
containers including the root, 64 unique members per object, 64 elements per
array. Duplicate keys, trailing documents and structural overflow invalidate
the entire record, even in optional data. Fields are required and exhaustive
unless specified. A negotiated [session minor](#session-minor) relaxes only
exhaustiveness, as described there. Object order is immaterial. Use JSON
booleans and finite numbers. Counters, sizes and versions are integral numbers
in 0…4294967295.
Do not wrap counters. IDs are 1…64 ASCII bytes from `A-Za-z0-9._:-`.
Display strings are nonblank plain text up to 256 UTF-8 bytes without control
characters. Render them literally. Descriptor paths have the same text rules
with a 2048-byte limit. The wire uses camelCase keys except inside the existing render-stream echo tag.

## Pairing

Pairing version 1 approves a device before revealing player or session state.
Approval belongs to the PC user, across games, and to one host key. The
`gameId` identifies the game on that PC. Discovery names and IDs are hints.
Hosts without pairing retain the existing protocol. A pairing-capable host
requires admission even when asking is off. Approval is enabled by default
once per-device levels are supported and the exchange has been reviewed.

The app authenticates the PC with a certificate pin. Browser approval over
HTTP keeps strangers out. A listener can still see play and use a live ticket
while its owner plays. Approval by name sends a browser key once, which a
listener can copy. QR approval protects that key from a listener who does
not also know the QR secret. An interceptor can replace the HTTP page itself.

### Entry and reduced offer

Probe `GET /client/session/offer.json?minor=1&lang=en` with the chosen
[language](#host-language). Reject redirects. Probes create no prompts or
player list. For a remembered app address try saved pins first. For a scanned
app pairing link check the certificate and probe inside pinned TLS.

Without a ticket a pairing-capable host answers 200 with this complete
minor-1 reduced offer (example values).

```json
{
  "sessionVersion": 1,
  "minor": 1,
  "gameId": "example",
  "streamVersions": [24],
  "autoSeat": false,
  "hostLobby": false,
  "layers": [{
    "layer": "C",
    "features": [{"id": "stream", "label": "Stream"}],
    "fallback": "Unavailable",
    "requires": ["stream"]
  }],
  "refusal": {
    "code": "approval-needed",
    "text": "Ask the host for access. Update the app or reload the game page to connect."
  },
  "pairing": {
    "version": 1,
    "k": "PEIac4K_ydVQw4xalGzE97rlbf4KNhXiYe6t9l0xXoc",
    "gameName": "Example",
    "ask": true,
    "methods": ["appQr", "digits", "webQr", "webName"]
  }
}
```

All shown `pairing` members are required. `version` is a positive counter,
`k` is the certificate fingerprint encoded as below, `gameName` is a display
string and `ask` is a boolean. `methods` is an array of unique IDs naming
supported paths, independent of whether a QR is showing. With `ask:false`
append `guest` and use refusal text “Update the app or reload the game page
to connect.” Ignore extra members and unknown method IDs with a minor, after
the encoding checks. A malformed object is `invalid_offer`. An unsupported
version or no usable method stops with the refusal text. The reduced offer
carries no player information, availability, icons, profile, predictor or
routes. It allocates no generation.

`session_start` on a usable v1 reduced offer returns
`{error:"seat_unavailable",code:"approval-needed",text,gameId,pairing}`.
Start admission separately. A host answers with minor 1 for any valid positive
minor query. An older minor client ignores `pairing` and displays the refusal
text for the unknown code. Without a valid minor query omit `minor`, `refusal`
and `pairing` together, so that the client shows generic unavailability. Old
legacy tabs need to reload. If the required pairing library is unavailable,
the offer alone answers 200 in the reduced shape without `pairing`, with
`refusal` code `unavailable` and display text. All other service requests
fail with 503 in that case, even when asking is off. A browser or an app
probing an unsaved host without a pairing scan shows the offer's text.

For a saved or scanned app host, if the certificate request or the pinned
connection fails, the app may make one GET of the offer at the same authority
over the entry's own scheme. Send no credential, ticket or join secret, and
refuse redirects. Only a valid offer without `pairing` and with refusal code
`unavailable` counts. In that case the app shows its own localized message
that pairing is unavailable on that host, discards the unauthenticated text,
stops, and keeps the pin and any saved credential. The missing-`pairing` stop
does not apply to this one answer. Any other answer or failure keeps the
`changed-key` stop. Save or trust nothing from this probe. It never starts
admission, a guest visit or a session.

### Pairing identity

The host has one self-signed X.509 certificate C and P-256 key per PC user,
shared by games that can reach the common key and device list, readable only
by that user. Only the host process loads or creates this state. The fixed name is `couch-host.internal`, with validity from the past to decades
ahead. A run-only key has its own in-memory list. Replacing a key invalidates
all approvals for that key. An unreadable key requires explicit repair or
replacement.

For new app enrollment, `GET /client/session/certificate.der` on the chosen
authority (HTTP for local HTTP entry, trusted HTTPS for HTTPS entry). Reply
200, `application/pkix-cert`, identity encoding, one exact DER certificate
C, 1…4096 bytes. Refuse PEM, chains, extra bytes and redirects. Hash the
whole body with SHA-256 as F and construct sole-certificate trust from those
same bytes. Match the scanned `k` if present and the reduced offer's
fingerprint. A returning app uses saved C directly.

Connect to the same host and port using HTTPS/WSS, SNI and expected name
`couch-host.internal`, exact leaf C, no early data or public-root fallback.
Obtain the reduced offer there and fix its `gameId` for this attempt. For
digits the initial offer is only a consistency check and the certificate
is a candidate until both confirmations. Save the pin only as specified in
the enrollment exchange. Guests retain the original transport and layer
limits. Every paired app TCP path uses the verified pin. Send a saved app
secret only inside that pin.

Index hosts by F and games on them by game ID. Remember all verified
addresses beside F. Compare addresses by canonical host and effective port
across schemes, including resolved IP and original name. Try every saved pin
for an address first, regardless of announcements. For a saved or scanned
pairing host a failed pin, changed fingerprint or missing pairing stops for
explicit re-pairing or removal. No HTTP fallback except the single
unavailable-offer probe in [entry and reduced offer](#entry-and-reduced-offer).
Pairing another fingerprint at that address moves only the address, keeping
the earlier PC's pin, credential and other addresses. Reconnect, rename,
another seat, address or game on that PC require no new approval for a known
app.

### Admission records and bytes

Use one control WebSocket at `/client/session/control`, or primary `/ws`
for the older page, through approval, selection and play. Use WS or WSS
according to the selected transport. Admission follows upgrade and precedes
session creation, subscriptions and any legacy envelope. A fresh local
handle owns callbacks and the socket. Keep WebSocket keepalives enabled.

Below, `>` is device to host and `<` is host to device. `record(a,b)` denotes
one JSON text message with `type:"record"` and exactly fields `a` and `b`.
Admission (including secondary socket attach) follows
[encoding and limits](#encoding-and-limits) with a 4096-byte limit including
combined fragments. Reject unknown fields, duplicate keys, unexpected
binary, invalid UTF-8, malformed binary strings, wrong order or state and
extra records. There is no generation, minor tolerance or `session_event`
for admission records.

Every binary field is a canonical unpadded base64url string, checked by
decoding and re-encoding.

| Field | Bytes | Characters | Meaning |
| --- | --- | --- | --- |
| `clientId` (I) | 16 | 22 | Local requester ID, one per fingerprint and storage namespace, shared across tabs |
| `requestId` (R) | 16 | 22 | Fresh enrollment ID, retained for recovery of that enrollment |
| `session` (L) | 16 | 22 | Digits session ID |
| `deviceId` (Dv) | 16 | 22 | Persistent device ID |
| `s` (J) | 16 | 22 | QR join secret |
| `k` (F) | 32 | 43 | Certificate fingerprint |
| `secret` (S0) | 32 | 43 | Native device secret |
| `key` (B) | 32 | 43 | Browser key |
| `claimSecret` (K) | 32 | 43 | Digits claim secret |
| `nonce` (Nd) | 32 | 43 | Device nonce |
| `challenge` (Nh) | 32 | 43 | Host challenge |
| `claim`, `commit`, `proof` | 32 each | 43 each | Hashes or MACs |
| `ticket` (T) | 32 | 43 | Control admission ticket |
| `admission` (A) | 32 | 43 | WebTransport admission value |

Use independent cryptographic randomness for non-derived values and fail
closed if it is unavailable. Device samples I, R, K and Nd. Host samples L,
Dv, Nh, S0, J, T, A and by-name B. Never reuse fresh values across exchanges.
I only limits requests. Compare secrets, hashes and MACs in constant time.
`name` (N) is a display string (1…256 UTF-8 bytes, nonblank, no controls),
exactly as entered without normalization. It labels the device without
fixing the player. Choose it before asking. `level` is `player`, `play` or
`full`. `expiresMs` is integer milliseconds 1…90000, rounded down from the
host's remaining deadline, expiring at zero.

Browser `address` (O) is its selected game HTTP(S) origin, ASCII 1…320
bytes, lowercase scheme, URL-serialized hostname (ASCII IDNA, canonical IP,
IPv6 bracketed), explicit decimal effective port including 80/443. No final
slash, user info, trailing dot, query or fragment. Use the
[host address rules](#transport-and-host-identity), also allowing a game's
own page at its serving origin. Compute O from the chosen game target before
the exchange. The challenge, launcher site and forwarded headers cannot
supply it.

The host reconstructs O independently from the actual listener scheme,
local port and validated Host. Require equal port and an accepted address
(the local destination IP, `localhost` for loopback, the machine's name or
its exact `.local` form, the advertised-host override or a name in the
certificate used). HTTPS also requires the matching TLS name. A tunnel uses
its actual published game endpoint. Reject arbitrary Host, suffix-only
`.local` matches, proxies claiming another authority and O mismatch. Reject
duplicate, missing or malformed Host on public HTTP/1.1 and duplicate or
null Origin. Separately check any Origin against the exact same origin or
configured client or legacy site including port. Missing Origin confers no
authority. The listener reports the certificate used (pinned, domain or
direct IP), TLS name, local address and port, and repeated Host, Origin and
X-Couch-Ticket. A handler unable to take these answers 503. The `appQr`,
`appProof` and `digits` flows require the pinned listener, and the `webQr`,
`webName` and `webOpen` flows forbid it.

#### Digests

Let H be SHA-256 and M(key,data) be HMAC-SHA-256, yielding all 32 bytes.
E(label,fields…) encodes the ASCII string `couch-pair/1/` plus label as its
first field, followed by the listed fields in order. Prefix every field,
including the first, with an unsigned two-byte big-endian byte count. Use
decoded binary and exact UTF-8 text bytes without BOM, terminator or JSON.

| Value | Computation |
| --- | --- |
| F, stored native verifier | H(C), H(S0) respectively, raw |
| `claim` | H(E("claim", K)) |
| `commit` | H(E("commit", Nd, claim, N, F)) |
| Comparison | H(E("code", L, F, claim, N, Nh, Nd)), first 8 bytes interpreted as unsigned big-endian integer, modulo 1000000 |
| Browser QR field sequence Q | F, O, I, Dv, N, Nd, Nh (separate fields) |
| QR key B | HKDF extract P = M(Nh,J), expand B = M(P,E("browser-key", Q) followed by the single raw byte 0x01) |
| QR proof | M(B,E("browser-qr", Q)) |
| Browser possession proof | M(B,E("browser-proof", F, O, Dv, Nh, Nd)) with fresh challenge and nonce |
| WebTransport prefix | First 16 bytes of H(E("wt-prefix", A)), in order |

Display the comparison as exactly six decimal digits with leading zeros
and one space after the third digit, for example `046 992`. Never transmit
the digits.

### Native admission

| Order | Checks |
| --- | --- |
| `> appQr(clientId,requestId,name,s)` | Only after QR fingerprint and TLS checks. Check J, time and count atomically. QR grants `player`. |
| `> digits(clientId,requestId,name,claim,commit)` then `< digitsChallenge(session,challenge,expiresMs)` | Device samples K and Nd first. Host reserves a wait, fixes the commitment, then samples fresh Nh. No second commitment on this socket. |
| `> reveal(session,nonce)` then `< compare(session,expiresMs)` | Consume the sole reveal, recompute commit with host's own F, destroy the wait on mismatch. Both compute the digits. PC shows N and the digits, device asks whether PC shows the same digits. |
| PC Yes yields `< claimReady(session,expiresMs)` | Both human answers are required, in either order. Both prompts start on No and ignore presses for 500 ms. |
| Device Yes and `claimReady` yield `> claimDevice(session,claimSecret)` | Match L throughout on this socket. Check live PC consent and H(E("claim",K)) once before consuming L. No saved pin on PC Yes alone. |
| Either approved path yields `< appKey(deviceId,secret)` then `> appProof(deviceId,secret)` | Host first saves only H(S0) provisionally. Device atomically saves C, F, verified addresses, Dv and S0 before proving. Storage failure cancels. Host checks type, ID and hash, promoting on first proof. |
| Returning first message `> appProof(deviceId,secret)` | Use saved credential inside saved pin, remembering newly verified addresses on successful proof. A matching native secret arriving over plaintext is revoked immediately and refused. ID alone cannot revoke it. |

The QR path skips the digits records. A key can be issued in the digits
path only after both confirmations. Wrong state or an exchange on another
socket fails.

### Browser admission (including older page)

| Order | Checks |
| --- | --- |
| `> webQr(clientId,requestId,name,address,nonce)` then `< qrChallenge(deviceId,challenge)` | Match scanned F to offer. Host samples fresh Dv and Nh for this socket. No QR use charged yet. |
| `> qrProof(deviceId,proof)` then `< webChallenge(deviceId,challenge)` | Device derives B, saves Dv and B before sending the QR MAC. Host checks it once against every live code, charges the matching code atomically and provisions at `player`. Send a new Nh only on success. |
| `> webName(clientId,requestId,name,address)` then `< waiting(expiresMs)` | Wait for PC consent by name, without digits. |
| PC Yes yields `< webKey(deviceId,key)` then `< webChallenge(deviceId,challenge)` | Provision random B and send it exactly once followed by fresh Nh. Device saves Dv and B. |
| Returning first message `> webOpen(deviceId,address)` then `< webChallenge(deviceId,challenge)` | Fresh Nh bound to this socket, Dv, F and O. |
| All three end with `> webProof(deviceId,nonce,proof)` | Sample fresh Nd, match Dv and use possession proof. Consume Nh before comparing, promote on first proof. |

Store Dv and B indexed by F in the page's origin storage before first proof,
or keep them in memory for the visit and warn when storage is unavailable.
Use `crypto.getRandomValues` on HTTP too. A browser on the game's own page
knows a device only in that origin (including address and port). The
dedicated site can know a PC across games. Keep J and derivation intermediates
in memory until `admitted` or abandonment. Host keeps J for its QR lifetime.
The browser QR path never sends J to the host. A browser over either scheme
has at most `play`.

A saved proof takes precedence over QR and guest. Otherwise use the scan
first, then `guest` if allowed, else `digits` or `webName` according to client.
`> guest(name)` as first message is allowed only with `ask:false`. It needs
no credential and gives unremembered `play`. A changed saved identity stops
for explicit pairing. A new browser origin without a saved device asks anew.

### Deadlines, recovery and refusal

Allow 10 s to open and per machine reply. Host allows 10 s for the first
record and each machine response. Challenges are single-use. Suspend the
machine reply limit for human decisions, allowing 90 s total from accepting
`digits` or `webName`, including both answers and `claimDevice`. Use monotonic
time. The device caps its deadline by 90 s from sending the request and by
now plus each received `expiresMs`, taking the shorter remaining time. No
late reply extends a deadline. Push answers. Never retry on the same socket.

Before admission `> cancel()` abandons the exchange and closes, as does a
local No. Disconnect abandons consent and invalidates challenges too. A
cancel crossing `admitted` keeps the saved key and ends only the connection.
Reconnect while waiting needs new R, L, nonces and human answers. A deliberate
PC No for `digits` or `webName` refuses new asks from I for 600 s. Under the
shared per-user lock allow four human waits total, one per I, two per source
IP and one in-flight enrollment per I. A concurrent duplicate loses with
`too-many-requests`, except the exact native QR recovery below. A human wait
occupies its quota until the 90 s end unless the PC answers sooner. Once
`digitsChallenge` is sent the global and address places stay reserved even
on close, cancel, error or bad commitment. Free the in-flight I reservation
on close, error or first proof. QR skips the human wait queue. Challenges
are bounded by connection limits and 10 s.

Each opening of a QR in a game generates fresh J and a random code ID. It
is valid while shown and for 120 s after hiding. Reopening preserves the
earlier code's own remaining time and count. **New code** ends all earlier
codes immediately. Count eight distinct successful provisions per code,
including pending first uses, with no refunds. Every such device keeps the
code ID. Show the name and Forget on provisioning, mark joined on first
proof. Forgetting a device provisioned by a code ends that code if still
live and redraws a new one before the displaying game acknowledges Forget.
PC approval by name or digits grants `player` by default with optional `play`.

Reserve list space atomically on provisioning. A provisional credential
expires 120 s from first issue. For a lost `appKey`, accept an exact repeat
of I, R, N and J if both provisional record and code are still live. Close
the earlier socket if open, take over its reservation, keep Dv and replace
S0 and its hash. No second use or timer reset, even at eight uses. Check this
before capacity checks. Never overwrite a promoted record or reissue a
forgotten or expired provisional record. Refuse a changed tuple or any other
remembered repeat as replay. Scope R to I and the accepting game. Keep QR
request IDs until both code and provisioning lifetimes end, manual request
IDs until the later of 90 s from request or provisional expiry. Web and
digits repeats cannot resend a key or reuse consent.

After a lost answer with saved credentials prove again, even against a
provisional record. For a browser QR loss keep J in memory and send `webOpen`
first. On `forgotten` only, a new `webQr` with fresh R may use J while still in
memory. A scanned attempt never switches itself to name approval. Ask for
another scan if it cannot recover. Other lost first keys need fresh approval
with a new R, except for the exact app QR recovery above.

At each proof and on insertion expire disconnected browser records at
5,184,000 seconds (60 days) or more since the later of last valid proof and
latest connection end across games. Connected devices and permanent app
approvals never age out. At 64 records remove only expired browser or
provisional records, else `list-full`.

Before admission `< pairError(code,text)` terminates. `code` is a string,
`text` is display text in the host default language. Invalidate immediately,
allow up to 2 s for the peer to close after text, then close with WebSocket
code 1008. Oversize uses 1009 and invalid UTF-8 uses 1007. Never echo
credentials. No answer or timeout closes locally. Display the text and stop.
Offer fresh approval for `forgotten` or `expired`. A denied proof cannot
fall back to guest automatically.

| Code | Meaning |
| --- | --- |
| `invalid` | Syntax, phase, commit mismatch or wrong transport |
| `replay` | Consumed request |
| `refused` | No, silence, bad proof or guest forbidden |
| `forgotten` | Missing saved ID |
| `expired` | Timeout or record expiring during check |
| `new-code` | Unknown, expired or exhausted code, or bad QR MAC (ask for a new code) |
| `too-many-requests` | Request limit |
| `list-full` | No room (forget a device first) |
| `changed-key` | Identity mismatch (may also be diagnosed locally) |
| `unavailable` | Host failure |

A bare old session join with a valid generation gets ordinary `denied`
with that generation and upgrade text, code `approval-needed` only with a
minor. It grants no admission. See also [refusals](#refusals).

### Ticket and session handoff

After proof under the shared lock check key, approval switch, device, proof
material, expiry and level, promote and record use atomically. Register a
cancellable connection before confirming under lock. Recheck on revision
change, rejecting deletion, key or credential replacement, level reduction
or newly forbidden guest. Serialize ticket publication with register
cancellation. A concurrent Forget either invalidates confirmation or finds
the registered connection. Never recreate a forgotten ID from a cached
decision.

The only successful admission finish is `< admitted(ticket,level)`. T is
fresh random, in memory only, bound to issuing process, control socket,
principal, effective level, peer IP, transport and game origin, then the
actual assigned route and allowed lanes. Normalize IPv4-mapped IPv6 to IPv4
for IP comparison. Check live registration on every request and atomically
register any child before work.

Stop the admission reader on `admitted`. Fetch the full offer with the ticket
on the same path and with the same minor and locale negotiation. Require
negotiated minor 1, the `gameId` fixed by the reduced offer and an ordinary
offer without `pairing`. Before join authorize only the full offer, list,
icons, profile and predictor under existing rules and the effective level. Only now run
`session_start`. A refused full offer closes the socket. The host requires
that a full offer succeeded before accepting `join`. Allow 5 minutes from
ticket issuance for selection regardless of refresh. The host then closes
normally; a client still showing the list proves again silently and keeps
the list. No ordinary host records before join.

Hand the open socket and single reader to session code with the returned
`viewGeneration`. The first ordinary message is `join` with no ticket echo
on its owner socket. Start 30 s and 120 s join limits from join, 30 s picture
limit from stream. For legacy primary `/ws`, skip full offer, session start
and generation; send the existing legacy envelope only after `admitted`.
Check legacy watch and joins separately.

Cancel, loss, timeout or leave ends the socket and ticket, invalidates
callbacks and cancels linked work. After start use the existing leave or
disconnect event. Seat change, retry and reconnect require fresh proof,
ticket and full offer. A secondary socket cannot transfer or renew T.

### Requests with tickets

Keep the shared list and live register outside any reloadable handler. An
incompatible handler answers 503. Check admission before dispatch, refusing
by default. Public access is
GET/HEAD of shipped page files, `/app-boot.json`, certificate and reduced
offer, restricted upgrades and browser preflights. Discovery is unchanged.
Internal endpoints retain their loopback and seat token checks. Seat pipes
inherit the allocating host's authorization. Loopback alone grants nothing.
Keep capture bearer, stream hello and audio token checks. Routes locate data
and preserve stable texture cache keys. A host that supports pairing never
exposes seat capture or seat-mode WebTransport listeners to the network,
even when asking is off.

Every admitted HTTP request carries exactly one `X-Couch-Ticket: <T>` header
without a Bearer prefix, including the full offer, list, icons, profile,
predictor, stream files and sound. Missing, duplicate, malformed, stale or
foreign credentials give 403 with empty no-store reply, including an invalid
ticket on the offer. Only absence of the header on offer yields the reduced
shape. Bad origin gives 403 before upgrade, host unavailability 503. Strip
ticket before relay. GET of legacy `/res`, `/models`, `/spines`, `/bg` and
`/geoclips` art may omit the ticket only for a peer IP with a live admitted
legacy connection. These contain no player data.

Every secondary WebSocket starts with `> attach(ticket)`, then waits for
`< attached()` before native protocol traffic. Includes
`/render-stream/ROUTE/ws` (picture and `render-stream-audio.1`), `/audio`,
`/ws?lane=audio`, `/ws?seat=ROUTE` with or without `lane=stream-audio`,
`/ws?watch=1` and any extra `/ws`. Only primary `/ws` without seat, watch or
lane can start legacy admission. Match T, route, lane and watch level. Only
an authorized legacy owner can attach a watch without prior join. Missing,
wrong or late attach closes with 1008 within 10 s, without data. Preserve
subprotocol. Terminate the external upgrade, consume attach and authorize
before opening upstream, then pass existing hello and frames unchanged.

Allow cross-origin OPTIONS before admission, without credentials or
application work. Allowed origin gets 204. Send `Access-Control-Allow-Origin`
with exact page origin on preflight and actual replies including errors, and
`Vary: Origin`. Allow GET, HEAD, POST, OPTIONS as supported by the route. Allow
headers `X-Couch-Ticket, Authorization, Accept, Content-Type, Range,
If-None-Match, If-Modified-Since` and expose `ETag, Content-Encoding,
Content-Length, Cache-Control, Last-Modified, Content-Range`. No wildcard
or credentials. Keep Origin checks on WebSockets too. Fetch with the ticket,
credentials omitted, redirect error and cancellation in the authorized
local-network permission window. Hand checked icon and art blobs to object
URLs, revoke after decode or disposal. Fetch sound into ArrayBuffer for Web
Audio or a blob URL for element playback, revoke on end or replacement.
Apply the same gate to worker, legacy and tunnel requests.

No credentials in URLs, cookies, redirects, logs, diagnostics or persistent
request caches. Private immutable textures may keep stable cache keys in
their authorized context. Never cache control data or credentials. The QR
fragment is the sole link secret.

### WebTransport admission

In native shared mode sample independent A per control. Before stream reserve
its prefix H(E("wt-prefix",A)) truncated to 16 bytes against control, peer IP,
route and assigned hub port. Resample on collision. If reservation fails omit
WebTransport. In a ticketed attempt with WebTransport,
`descriptor.webTransport` requires `admission` beside `port` and
`certificateHashes`. Preserve it through core and shell handoff. Derive the
prefix from A. Only non-pairing hosts use the [route prefix](#webtransport).
Browsers stay on relay.

Picture and sound use that prefix with different UDP source ports. The QUIC
v1 Initial destination ID is the prefix followed by four random bytes.
Reject wrong source IP and stale prefixes. For a fresh Initial on a reused
source tuple, validate a different prefix and IP first, then retire the old
flow before routing the new one. No migration across admissions. Forward
ciphertext unchanged. Require one lowercase `x-couch-ticket` header inside
encrypted HTTP/3 CONNECT to `/render-stream` and independently to
`/render-stream?protocol=render-stream-audio.1`, with the existing certificate
hash pin. Check before accepting. Resources inherit the checked live
connection.

For each CONNECT the seat opens a private WebSocket to the allocating host's
loopback browser port `/internal/wt-check`, using the existing
`X-CouchCoop-Pipe-Token` (64 hex digits, owning seat). Send
`> check(ticket,port,lane)` with observed loopback QUIC peer port (integer
1…65535) and lane `picture` or `audio` from the actual protocol. Host maps
(authenticated seat, forwarded loopback source port) to live flow, requiring
the same T, prefix entry, route, lane permission and owner. Atomically
subscribe then `< checked()` within 1 s. Otherwise close and reject CONNECT
403. Seat closes check on QUIC end. Host closes it on invalidation. Either
loss ends the WT session. Seats need no PC key or device list.

Normal leave starts QUIC close before control leave. Invalidate the ticket
immediately and stop application work on check loss, allowing opaque
forwarding for at most 2 s to deliver the close. Revocation ends flows
immediately, including linger. Other viewers continue. Failed opening within
3 s falls back to relay with the same ticket and descriptor. Loss after
opening requires fresh control, proof, T, A, prefix, source ports and checks.
The existing [sound](#sound) limits including 5 s apply.

### Levels and changes during play

Each level includes the preceding one.

| Level | Allows |
| --- | --- |
| `player` | Any player's seat, including one in use with a notice to that player. PC screen access is forbidden. |
| `play` | Also PC gameplay, with its dialog, pause menu, settings and main menu closed to this level |
| `full` | Every PC game screen including its pairing dialog and controls for approval, level and Forget, only for apps over the pinned connection |

The developer console is unavailable at every level. An unreadable screen
state is closed. Check screen and level in picture, audio, input, settings
and the player list. When asking is off approved devices keep saved levels,
and guests get `play` without storage.

For a ticketed attempt, raising a level updates rights in place. After join
send these ordinary records with the current positive `viewGeneration`.
Before join queue the latest level until join.

| Type | Additional fields | Handling |
| --- | --- | --- |
| `level` | `level` | Effective access level above |
| `screen` | `reason`, `text` (display string) | PC screen blocked; cut picture, audio and input before any further frame |
| `screenOpen` | none | Resume after recheck |

`reason` is one of `dialog`, `menu`, `settings`, `main_menu`, `unreadable`.
Show the explanation while blocked and remove it on `screenOpen`. A blocked
join gets `denied` with its generation, `code:"screen-closed"`, `text` and
`reason` with minor 1. In a ticketed attempt the core preserves the
WebTransport admission value, passes known refusal codes and reasons to
the shell and validates the three new records. A session without a ticket
follows the existing minor rules. Legacy sends these three records without
generation once its envelope starts.

Owner end revokes T and closes children immediately. Forget, key
replacement, level decrease and approval re-enabled revoke affected entries
including pending and lingering flows, and release held inputs. On re-enable
invalidate all outstanding tickets, disconnect guests and silently re-prove
approved devices at their saved levels. The shared per-user list revision
increases with every change. Read, change, write a new file and rename under
lock. Each
running game watches the file and checks the revision at least once per
second, applying changes before acknowledgement. Forget, level decrease
and re-enable succeed only after every running game applies them. After
3 s report games still awaiting acknowledgement. Block new admission if the
file is unreadable or lock unavailable, and end connections after 5 s of
failure.

### Pairing QR links

Use a single ASCII byte-mode segment, error correction M, smallest fitting
version, four quiet squares each side. Literal member order below, no
escaping. X is a canonical allowed HTTP IPv4 and explicit decimal port
1…65535 without leading zeros. Y is one distinct alternate home IPv4 per
[other addresses](#other-addresses-in-a-link) inheriting that port. U and V
are configured HTTPS origins without trailing slash, canonical as serialized
by URL.origin, with no credentials, paths, query or fragment. F and J are the
base64url fingerprint and join secret above. Optional `f` is an independent
32-byte base64url tunnel fingerprint.

| Form | Link |
| --- | --- |
| Game page and app | `http://X/#a=Y&k=F&s=J` (omit `a=Y&` if absent) |
| Dedicated site | `U/#host=http://X&k=F&s=J` |
| Older site | `V/?h=X#k=F&s=J` or `V/?h=X&f=f#k=F&s=J` |

Apply the 2048-character scan limit, refusing duplicates, unknown members,
malformed or partial pairing fragments without downgrade, and the usual
address and text rules. Refuse rendering over QR capacity. Never truncate.
Follow the usual choice of address and freeze it. Leave J out of the shown
address and copied link. Extract the QR fragment into memory at browser
bootstrap before loading other scripts, then immediately remove it with
`history.replaceState`. Discard it on edit of target, cancel or completion.
Never store J or send it to telemetry or logs.

Where the browser blocks the HTTP game from the dedicated site, explicit
**Open the game's page** may carry just the validated `http://X/#k=F&s=J`
for the selected X. Build this from validated fields. No saved credential
or ticket crosses origins. The destination's storage applies and the
dedicated site's saved-device continuity does not.

Old native readers of the first form with `#a=` drop the malformed alternate
list but retain a valid front origin. A bare `#k` fails. The old `#host=` reader
takes the whole tail as address and fails. The `?h=` reader ignores the
fragment and uses `h` and optional tunnel `f` where supported, so the older
page asks by name. Deploy the new dedicated-site reader before a game
displays its new form. The pairing forms are additions to the existing
unpaired link readers.

## Offer

GET `/client/session/offer.json` before each attempt, with the
[session minor](#session-minor) and [language](#host-language) queries. A
[pairing](#pairing) host first gives the reduced offer and requires a ticket
for the full offer. For example,

```json
{
  "sessionVersion": 1,
  "gameId": "example",
  "streamVersions": [24],
  "autoSeat": true,
  "hostLobby": false,
  "settingsAnchor": "top-center",
  "layers": [{
    "layer": "C",
    "features": [{"id": "stream", "label": "Live view"}],
    "fallback": "Live view required",
    "requires": ["stream"]
  }]
}
```

`gameId` is an ID. Require session 1 and positive stream versions including
render-stream/24. Require auto-assignment or a host-rendered lobby. Prefer
auto-assignment when both are available. Otherwise explain that a pre-seat
choice is unavailable and do not join. Only a definitive readable 404 or 410
on the offer warrants advice to use a previous client or update the host.
Never switch automatically.

Optional `settingsAnchor` positions the shell gear in C and higher layers.
Use `top-left`, `top-center`, `top-right`, `bottom-left`, `bottom-center` or
`bottom-right`. Missing and unsupported values resolve to `top-right`.
This hint cannot suppress controls or change bindings.

The ordered layers are C (stream), optionally B (data profile), then optionally
A (predictor). Each lists one or more features with unique IDs across layers,
display labels, a display string describing fallback, and `requires`, a list
of distinct installed primitive IDs. B adds `schema: 1`, `bytes` in 1…65536
and `sha256` (64 lowercase hexadecimal characters) for
`/client/session/profile.json`. A adds `abi: 1`, `bytes` in 1…524288 and
`sha256` in the same representation for `/client/session/predictor.wasm`.
Stop at the first malformed, unsupported or out-of-order layer. Ignore any
suffix after A. Failure of C prevents join.

Call `session_start` with `{offer, installed, preference}`, where offer is
the raw string, installed is a list of up to 64 distinct primitive IDs and
optional preference is the player's maximum layer (`C`, `B` or `A`, default A).
Advertise installed primitives only for enabled implementations. The result
is `{ok:true, viewGeneration, gameId, settingsAnchor, seatMode, available, selected}`.
Seat mode is `auto` or `lobby`. Available contains the supported prefix of
layer objects. Selected is the highest available layer within preference.
Fetch only selected extras in dependency order. C makes no artifact requests.
On failure discard the failed layer and dependents using the fallback event.
A preference change starts a new attempt. Both clients use the highest
compatible layer. In **Settings**, turning off **Local prediction** limits it
to B, and turning off **Extra controls** limits it to C. In the web client,
changing the limit during play uses [the way back](#the-way-back). A fallback
leaves the stored preference unchanged. Automatic reconnect and seat
changes use the last attempt's layer as their maximum, including after an
artifact or runtime downgrade.

### Host language

The first offer request always names the client's language, including on
a probe. For example, `GET /client/session/offer.json?minor=1&lang=es-419`.
Hosts ignore unknown query keys. With a minor, a host that can localize
its own text may include `"languages":["en","es-419","zh-Hans"]` beside
`"minor":1` in the offer. A missing or unsupported request language selects
the host's default. Clients that omit the query can still join.

`languages` holds 1 to 64 distinct tags, compared without regard to ASCII
case. Each is at most 64 bytes, starting with 2 to 8 ASCII letters, followed
by zero or more hyphen-separated subtags of 1 to 8 ASCII letters or digits.
Use standard language tags. Unknown languages are allowed. A malformed list
or a list without a minor is `invalid_offer`, as for the adjacent switches.
On success `session_start` returns the validated list when present.

Both clients try the device preferences in order, using the same
[locale rules](../design/locale-cases.json) as for their own text. For each
supported preference, prefer its canonical tag, then the first equivalent
tag in the list. Use the host's exact spelling. With no match or no list,
omit `lang` from all further requests and from `join`. When another tag
matches, fetch the offer once more with that tag before using its layers.
If the client fell back to English, the host offers English and no device
preference matches, request the offer again without `lang` for the host's
default profile. Use the new offer and omit the tag if the host no longer
offers it.

For a match, use that same tag on the following requests and message.

* `GET /client/session/profile.json?minor=1&lang=es-419`
* `GET /client/session/players.json?lang=es-419` on every refresh
* `{"type":"join","viewGeneration":1,"sessionVersion":1,"streamVersion":24,"shaderMode":"parametersOnly","layer":"C","minor":1,"name":"Alex","lang":"es-419"}`

The offer's layer B `bytes` and `sha256` describe the exact profile served
with the same minor and language. An unsupported language describes the
same profile as an omitted language. Keep all existing query fields.
Predictors, icons and the control socket URL are unchanged. The optional
`lang` on the shell's `join` event is valid in every layer, including after
downgrade. The core accepts only an exact member of this attempt's list
and copies it to the wire. Otherwise supplying it is `invalid_input`. See
the [language vectors](vectors/session/languages.json).

The host supplies setting labels and help, preset and action names,
disabled-player reasons and join progress. Display them verbatim. The
client uses its own catalogue for core errors such as `invalid_players`
and for [known refusals](#refusals). Player and game names stay unchanged.

### Older page

With a negotiated [minor](#session-minor), the offer may include a top-level
`otherPage`, for example `"/old"`, including alongside [`refusal`](#refusals).
It starts with `/` followed by at most 64 ASCII letters, digits, hyphens,
underscores or slashes. No `//` or `..` is allowed. After the usual encoding
checks, ignore an invalid value. The core returns a valid path unchanged
in `session_start`, including on a refused offer. See the
[older page vectors](vectors/session/other-page.json).

Show **Open the older page** at the end of **Settings → Advanced** and
beside the explanation for `picture-unsupported`, a first picture missing
30 seconds after `stream`, or a browser without WebGL 2. In the last case,
explain that WebGL 2 is unavailable and stop automatic retries. Without a
valid path omit both controls. Only the player's action opens the path on
the origin that made the offer, in the same tab on the web or in the system
browser from the app.

### HTTPS way

An HTTP offer to a client that sent a [minor](#session-minor) may include
top-level `secure`, for example,

```json
{
  "site": "https://client.example/#host=http://192.168.1.5:13337",
  "address": "https://192-168-1-5.example:13337/",
  "way": "Domain name"
}
```

All three members are optional. `site` is the dedicated client site that
reaches the PC through local network access. `address` is the host's own
HTTPS page, present only while it works. `way` names the HTTPS option in
the PC's connection window, in the PC's language. It may be present before
anyone sets that option up.

Both addresses are absolute URLs starting with `https://`, with a host,
an optional port, no credentials, and at most 256 characters each. `way`
is nonblank display text at most 64 characters long with no control
characters. After the usual encoding checks, the core ignores an invalid
`secure` value and any invalid or unknown member. `session_start` returns
only the valid members unchanged, including on a refused offer, and omits
`secure` when none remain. See the [HTTPS way vectors](vectors/session/secure.json).

Only a web page itself served over HTTP uses this hint. Show it below
**Unencrypted local connection** in Settings and as a quiet line in player
selection. Before showing `address`, probe it once per page visit with a
no-CORS fetch limited to 5 seconds. A failed probe removes the
address and also prevents the WebKit fallback to `way`.

Chromium links to `site` if it has local network access and a `site` is
advertised, without probing `address`. Otherwise it can link to `address`, as
can Firefox and the remaining browsers outside WebKit, iPhone and iPad.
WebKit and all browsers on iPhone and iPad show `address` as selectable text
with **Copy**, below a single instruction to paste it into the address bar
that includes the benefit of HTTPS. Without
an advertised `address`, they can instead instruct the player to choose
`way` on the PC and scan its code. That instruction includes the benefit of
HTTPS and explains in one paragraph that the router may block the page
and the player can keep using the current one.
These browsers never link to the address. On iOS 27, a link from the HTTP
page keeps the slow browser mode even after reloading HTTPS. On iPhone and
iPad, the hint can promise that HTTPS is often much faster. Elsewhere it can
describe the benefits HTTPS actually brings, such as keeping the screen on
and installation. A dedicated HTTPS site reaching an HTTP host cannot
offer local prediction on that connection.

Show no hint if there is no usable way for this browser. An HTTPS page,
including the dedicated client with an HTTP host, does not show the hint
or perform its probe. The native client does neither.

### Player selection

A host that offers player selection adds top-level `players: true` to an offer
with a [minor](#session-minor). A non-boolean value is `invalid_offer`. The
shell includes `players` in `installed` if it supports this extension. When
both sides support it, `session_start` returns `players:true` in every layer.
The negotiation lasts through a downgrade. Without it the shell uses the
existing join flow.

GET `/client/session/players.json` from the same host with this negotiation.
For example,

```json
{
  "revision": 1,
  "nameEntry": true,
  "players": [
    {"id": "player1", "name": "Alex", "host": true, "devices": 1, "joinable": true},
    {"id": "player2", "name": "Sam", "icon": "/client/session/icons/player2.png",
      "devices": 0, "joinable": false, "reason": "Waiting for access"}
  ]
}
```

The response is a snapshot, subject to the [encoding rules](#encoding-and-limits)
with a size limit of 65,536 bytes including whitespace. `revision` is a
counter and `nameEntry` is a boolean indicating whether a new name can get a
place. `players` has zero to 64 entries. Each has a unique `id` with the ID
rules above, a display string `name`, an integral `devices` in 0…64 and a
boolean `joinable`. Optional `host` is a boolean and optional `reason` is a
display string. Optional `icon` is a descriptor path under `/client/session/`
with a nonempty suffix and no `..`, query, fragment, backslash or host,
including after URL decoding. Escapes must decode to valid UTF-8 and cannot
contain another escape. It names a PNG or WebP of at most 256 KiB. A missing
icon or a failed icon fetch or decode leaves the icon out of the displayed row.

Call the stateless `session_players` with `{text}` containing the original
response. It returns `{ok:true, revision, nameEntry, players}` or
`{error:"invalid_players", text}` with a display string explaining the error.
A malformed list is refused in full. While the shell shows the list it asks
for a fresh snapshot at most once per second.

With negotiated `players` the `join` event and wire message may include
`playerId` in C, B or A. It is an ID from the list or from the last seat of
this session, and may never appear together with `seatId`. A join still
requires a nonblank display string `name`. When nobody can be chosen, such as
in the main menu or at a single player's screen, both clients ask for a name
if none is stored. They do not invent a name or take it from the device.

With this switch the host's `seat` includes `playerId`, including for a join
by name alone or to the host's own screen. The ID names the place for as long
as it belongs to that player in this session of the host. The core passes it
through in the seat effect when negotiated. Keep it in memory for the way back
after a lost connection. The shell first tries that ID.

Joining an active player shares that player's screen. If the player has
left the list or the place has changed hands, the host joins the device by
the name supplied with the ID. In a lobby this gives the player their
existing seat or a new one. In a running game a name that matches nobody
returns `name-unknown` and the client returns to player selection without a
message. A manually chosen `seatId` follows the separate rule in
[choices and selections](#choices-and-selections).

### Refusals

An offer that refuses a join is an ordinary offer with `autoSeat:false` and
`hostLobby:false`. With a negotiated [minor](#session-minor), the host may
include `refusal: {"code":"access-off","text":"Access to the host screen is off."}`.
Without the minor the offer has its previous shape. With a usable auto seat
or host lobby, ignore `refusal` after checking the encoding rules.

The refusal has a string `code` and a display string `text`. The codes are

* `name-unknown` when no player matches the supplied name;
* `place-taken` for compatibility with hosts that refuse a changed place;
* `access-off` when access to the host's screen is off;
* `picture-unsupported` when the host cannot stream its picture;
* `approval-needed` for the [reduced offer](#entry-and-reduced-offer) or
  a pre-admission join;
* `unavailable` for a pairing host without its required library;
* `screen-closed` for a [blocked join](#levels-and-changes-during-play).

`session_start` returns `{"error":"seat_unavailable","code":code,"text":text}`
for a refused offer with a known code, omitting `code` for an unknown string.
With no `refusal` it returns `{"error":"seat_unavailable"}`. In either case
the result also includes a valid [`otherPage`](#older-page) if supplied.
A refusal does not start an attempt or advance
the generation. A malformed refusal on an otherwise unavailable offer is
`invalid_offer`. The [refused offer vectors](vectors/session/refused-offer.json)
and [pairing offer vectors](vectors/session/pairing-offer.json) contain the
complete offers and expected core responses for each code.

With a negotiated minor, `denied` may include a `code` alongside `text`, using
the same words. For a ticketed attempt a `screen-closed` denial also includes
its [screen reason](#levels-and-changes-during-play), which the core passes
through. Separate admission failures use
[`pairError`](#deadlines-recovery-and-refusal). The core passes a known code
and the text to the shell in the denied effect, and leaves an unknown code out. The effect is followed by the
usual release and close with reason `denied`. Without the minor, the host
sends the original `denied` record. For both offers and denials the shell
explains `access-off` and `picture-unsupported` in its own language. Show the
host's text for unknown or absent codes. Without a refusal text the client
explains the unavailable seat itself.

Clients never show `name-unknown`, `place-taken` or their text, whether
received in an offer or in `denied`. For a `place-taken` join with
`playerId`, immediately try once more by name alone, using the picked row's
name or the name used to join before the loss. Only an ID sent in the join
permits this retry. An ID assigned by a subsequent `seat` record is for
reconnecting. `name-unknown` already answers a name and is not retried.
If a join by name gets either code, return to player selection even with
automatic join enabled or an empty list. For a manually chosen `seatId`,
both clients return to player selection and say “The selected seat is
unavailable. Choose a player.” for either code. Neither retries by name. See
[choices and selections](#choices-and-selections).

### Picture shape

A host that accepts a picture shape adds top-level `aspect: true` to an offer
with a [minor](#session-minor). A non-boolean value is `invalid_offer`. The
shell includes `aspect` in `installed` if it supports this extension. When
both sides support it, `session_start` returns `aspect:true` in every layer.
The negotiation lasts through a downgrade.

With negotiated `aspect`, the `join` event and wire message may include an
`aspect` number. It is the width divided by the height of the box in which the
shell fits the picture, a finite number from 0.25 through 5. Include any
letterboxing in the box. The web client uses the layout viewport. On a taller
than wide page with a coarse primary pointer, it turns the game picture by
90 degrees and uses the viewport's height divided by its width. A client
that automatically enters full screen after the first picture uses the
screen size at join. One that turns the phone for the game sends the turned
shape in `join`, before the turn is done if need be. Opening the client's keyboard, menus or settings does
not change the box.

The shell includes the ratio in `join` whenever it knows the box, and
otherwise sends it after the first `stream`. Omit values outside the limits.
The host chooses the picture size and supplies it in the stream descriptor.
The client never derives the host's size from the ratio.

From the first `stream` record on, the shell may send another `aspect` event
with the same numeric field, and the core sends
`{type:"aspect",viewGeneration,aspect}` if the value differs from the last
one sent in the attempt, including in `join`. This needs no control access.
The shell waits for 400 ms of quiet after a change before sending it. During
a cold launch the shell holds a pending change until that quiet period has
passed and a stream has arrived. Discard any pending change with the attempt
and measure again at the next join. The core has no clock. It refuses an
aspect event before `stream`, or without the negotiation.

The host treats `aspect` as negotiated for an attempt once it has received a
valid `aspect` from the client in that attempt, in `join` or in an `aspect`
message. Until then it sends no `ending` record and closes control on a
presentation change as it does for a client without the switch. The shell
handles that close as a lost connection.

### Optional drag continuity

A B feature with ID `dragContinuity` advertises support for handing an
existing drag to a new binding. Include `dragContinuity` in `installed`
only when the shell supports this extension. If both sides support it
and the selected layer is B or A, `session_start` also returns
`dragContinuity:true`. Pass that result to the separate profile handle.
Only in this case include `dragContinuity:true` on the wire join, and
omit it if the client has already fallen back to C. A legacy join has
no such member and receives unextended records. A downgrade to B keeps
the negotiation. When draining in-flight records after a downgrade to C
use the negotiated shape without acting on the discarded records.

### Optional stream identity

A B feature `{"id":"streamIdentity","label":"Extra controls on a shared screen"}`
lets the host associate a picture connection with this device. Include
`streamIdentity` in `installed` when the shell supports it. If both sides
support it and B or A is selected, `session_start` returns `streamIdentity:true`
and the join carries `streamIdentity:true`. A downgrade to B retains the
negotiation. A C join or fallback to C omits the extension.

With this extension, every `submitted` event must include `streamId`, the
32 lowercase hexadecimal digits of the receiver stream whose picture was
submitted. A missing or malformed ID is `invalid_input`. Stream announcements
alone never establish submission.

### Host shaders

A host can let clients run the game's own shaders. It adds top-level
`hostShaders: true` to an offer with a [minor](#session-minor). Any value that
is not a boolean is `invalid_offer`. A shell that can run them includes
`hostShaders` in `installed`, over HTTP as well as HTTPS. If both sides support
it, `session_start` returns `hostShaders:true`, the core joins with
`shaderMode:"host"` in every layer, and the receiver starts without its
parameters-only mode. Otherwise the join has `shaderMode:"parametersOnly"` and
the receiver must refuse shader code.

The native client notes the host's address in a file while its shaders start. It
removes the note after five seconds of pictures, or when the view closes. A note
found at the next start means that the app ended in between. The next session
with that host then leaves `hostShaders` out of `installed` and says that game
effects are off this time. Leaving that session and joining again retries them.

Shader code comes from the host and is compiled and run by the client's
graphics driver. It draws the picture and has no access to files, the network
or the player's input. A faulty shader can still stall or crash the graphics
driver. HTTP does not protect the code from others on the network, so join a
host over HTTP only on a network you trust.

### Picture resolution on this device

Under **Performance**, Picture resolution changes the resolution of the whole
picture on this device. The choices are 100% (the default), 75% and 50%.
Lower resolutions can reduce device work and soften text. The choice takes
effect during play and stays across sessions and reconnects, in every game.
In the web client it is remembered for each web address, like the motion
switches. Other viewers keep their own resolution, and input continues to use
the presentation coordinates. The setting is available without a session, is
never part of a host's settings profile, and sends no settings to the host.

### Motion on this device

Under **Performance**, each player can change what moves on their own device.
The three switches default to on, including on phones. Each takes effect
during play and the device remembers it across sessions and reconnects.
Other viewers of the same screen keep their own choices.

* **Moving effects** appears when the client runs the host's shaders. Off
  holds their `TIME` still. The native app disables this switch if it skipped
  the shaders after a crash.
* **Moving particles** holds GPU particles still when off. A burst still
  disappears at the end of its lifetime. The host's `still_particles` setting
  controls CPU particles for the entire screen separately.
* **Moving background** holds the marked background still when off. If the
  receiver cannot hold it, the picture keeps moving and the choice stays set.

The last two switches work independently of host shaders. The receiver asks
for the background group when connecting, even with motion on, so a change
during play needs no new connection. The switches send no settings to the host.

### WebTransport

A host can send the picture and its files over WebTransport, on a UDP port.
Control stays on its WebSocket. The host adds top-level `webTransport: true` to
an offer with a [minor](#session-minor). Any value that is not a boolean is
`invalid_offer`. A shell that can connect this way includes `webTransport` in
`installed`. If both sides support it, `session_start` returns
`webTransport:true` and the core joins with `webTransport:true` in every layer.
Set `COUCHCLIENT_WEBTRANSPORT=0` on the native client to leave it out. The web
client does not include it.

The `stream` descriptor of such an attempt may then also have

```json
"webTransport": {"port": 13338, "certificateHashes": ["<64 hex digits>"]}
```

`port` is 1…65535. `certificateHashes` holds 1 to 4 SHA-256 digests of the
server's certificate, each 64 lowercase hexadecimal characters. Both members
are required. In a ticketed attempt, `admission` is also required and preserved
as specified in [WebTransport admission](#webtransport-admission). Ignore
other members. A malformed required member is `invalid_control`. Without
the negotiation, `webTransport` is a field the attempt does not know: with a minor it is ignored, otherwise it is refused.

A pairing host also supplies the admission value. The client builds the
rest of the connection as follows.

* The address is `https://<IPv4>:<port>/render-stream`, from the host the
  player joined. A joined name is resolved to an IPv4 address.
* Without pairing the connection ID prefix is the first 16 bytes of SHA-256
  over the ASCII text `couch-webtransport/1:` followed by the 32-digit route, exactly as the
  descriptor's `resourceBase` writes it. Route
  `00112233445566778899aabbccddeeff` gives the prefix
  `027b45f13d8f0271ca76ac8d98eca554`. With a ticket instead use the prefix
  derived from `admission` and put the ticket in the encrypted CONNECT as
  specified in [Pairing](#webtransport-admission). Always set the prefix.

Resource requests go over the same session. `resourceBase` stays the relay's.

From the arrival of the descriptor, the client has 3 s to resolve the name and
connect. If the connection never opens, it goes on over the relay with the same
descriptor and control connection, without a second join, and tells the player
why, naming the UDP port. It does not ask that origin again until the app
restarts, and keeps saying why meanwhile. Leaving, pausing or losing the control
connection meanwhile ends the attempt without trying the relay. Losing control
access does not. An opened connection that is lost reconnects like any other.

A client that ends an attempt starts the WebTransport session's close before it
sends `leave` or closes control. It does not wait for the close to finish. A host
that forwards the UDP port and stops as soon as the session ends can therefore
cut the close off, and the host's end of the connection then stays open until it
times out.

The connection is encrypted and accepts only a certificate with one of the
hashes. Over `http://` the hashes arrive in the clear, so the host is not
verified, and controls, names and settings stay unencrypted. The client says so,
and names the UDP port when it differs from the joined one.

### Sound

A host can send the game's sound of a player's seat. It adds top-level
`audio: true` to an offer with a [minor](#session-minor). Any value that is not
a boolean is `invalid_offer`. A shell that can play it includes `audio` in
`installed`. If both sides support it, `session_start` returns `audio:true` and
the core joins with `audio:true` in every layer. This negotiation does not
depend on [WebTransport](#webtransport). A downgrade keeps it.

The web client includes `audio` whenever the browser provides `AudioContext`,
even with Sound off. The receiver uses an `AudioWorklet` where available and
plays on the main thread otherwise, including on plain HTTP pages without a
worklet. The [cached release](#installation-and-updates) includes the sound
receiver, worker and worklet. The page loads the receiver only when opening a
track, so the first picture never waits for it.

Set `COUCHCLIENT_AUDIO=0` on the native client to leave `audio` out and hide its
sound settings. A native client whose receiver adapter cannot play sound does
the same.

The `stream` descriptor of such an attempt may then also have

```json
"audio": {"token": "<64 lowercase hex digits>"}
```

`token` is the credential of the seat's sound track, 64 lowercase hexadecimal
characters. Members besides it are ignored, and any other form is
`invalid_control`. The member is absent on the host's own view. Without the
negotiation, `audio` is a field the attempt does not know: with a minor it is
ignored, otherwise it is refused.

After a descriptor with `audio`, the client may turn the sound on and off:

```json
{"type": "audio", "viewGeneration": 1, "on": true}
```

The shell's event for it is `{"type":"audio","on":true}`. Before that
descriptor, or when it had no `audio`, the core refuses the event as
`wrong_phase`. The event does not need control access.

The host answers each of these records, in order, with

```json
{"type": "audio", "viewGeneration": 1, "state": "on"}
```

`state` is `on`, `off` or `unavailable`. The host may also send `unavailable`
unasked. The core passes the record to the shell. Another state, or the record
before a descriptor with `audio`, is `invalid_control`. Without the negotiation
it is a record of an unknown type: with a minor it is ignored, otherwise it is
refused.

Sound uses a separate connection of the same kind as the picture. The web
client uses the relay for both. The native client uses WebTransport when the
picture does, or the relay if the picture starts there or WebTransport did
not open.

Over WebTransport:

* The address is `https://<IPv4>:<port>/render-stream?protocol=render-stream-audio.1`,
  with the IPv4 address, port, certificate hashes and connection ID prefix of the
  picture's [WebTransport](#webtransport) session.

Over the relay:

* The address is the descriptor's `url` on the host the player joined, `ws://` or
  from an `https://` host `wss://`, with the subprotocol `render-stream-audio.1`.
* Assets are fetched from the descriptor's `resourceBase` on the same host and
  port, over `http://` or `https://`.
* The browser checks the `wss://` certificate. The native client uses the same
  certificate authorities as for the picture. It uses the file named by
  `network/tls/certificate_bundle_override`, else the system's authorities,
  else the adapter's built-in list.

Over both:

* The credential is `audio.token`, and the view token is the descriptor's
  `token`. The relay's receiver is not given `audio.token`. The web client
  removes the whole `audio` member before passing the descriptor to the
  picture receiver.
* The connect timeout is 5 s.
* A track that gives up does not try the other kind of connection.

Sound is off until the player turns it on. The player's choice and volume are
saved on the device for every game and host.

At a volume of 0 the client asks the host as it does with Sound off, so that the
host sends no sound: the track closes and `off` is sent. A volume raised from 0
while Sound is on is a new wish, as turning Sound on is. A change between two
volumes above 0 changes only how loud the track plays. Sound stays on in the
client at 0: the choice and the volume are kept, the volume stays usable and no
reason is shown. A session that starts so sends nothing until the volume is
raised.

The web client starts one `AudioContext` per page during a player gesture.
Turning Sound on or picking a player with Sound already on can start it.
After an automatic join, if the context has yet to start, the Sound page says
“Tap to start the sound”. The first tap or key press in the picture starts
the context and still reaches the game. The client waits for the context to
start before asking the host for sound.

The records below follow the player's wish, which is on while Sound is on and
the volume is above 0. Hiding the web page temporarily counts as turning Sound
off. The track closes and the saved settings stay the same. Showing the page
again with Sound on and volume above 0 counts as a new wish.

* The client sends a record only when the descriptor has `audio` and the
  picture's connection has opened, over WebTransport or the relay. A shell whose
  receiver adapter cannot play over a WebSocket sends none over the relay and
  says so.
* At most one record is unanswered. A change made meanwhile waits, and only the
  newest wish is sent after the answer. `on` is sent only while the host's last
  state is not `on`, so `off` is answered by `off` alone: an `unavailable` that
  arrives while `off` is unanswered came unasked and is not its answer.
* The track opens when the player's wish is on and the host's state is `on`.
  A wish that turns off closes the track, then sends `off`.
* The track reconnects by itself. If it gives up, the client sends `off` and
  keeps the player's choice.
* After the track gives up or the host sends `unavailable`, the client waits
  for a new wish or a later session before asking again. Turning Sound off
  and on, raising the volume from 0 or returning to a hidden web page can
  each start a new wish.
* The track is closed before the control connection when the player leaves,
  disconnects or changes seat, when the app is paused and when the attempt ends
  for another reason. Each new attempt opens its own track using the saved
  settings. Losing control access, a downgrade and the open panel do not close
  it.

While the player's wish is on and sound cannot play, the panel says why. No
sound failure ends the attempt.

### Session minor

A minor lets a later host add to session 1 without ending the attempt of a
client that does not know the addition. This version speaks minor 1.
[Pairing](#pairing) uses minor 1 for the reduced offer and ticketed ordinary
session records, with its own strict pre-session admission records.

A client requests `/client/session/offer.json?minor=1&lang=en` for English.
A host that predates minors ignores the query and answers without `minor`.
A host that has one adds
top-level `minor: 1`, and layer B's `bytes` and `sha256` then describe the
profile at `/client/session/profile.json?minor=1`, which the client requests
instead of the plain path. With a [host language](#host-language), append
`&lang=` and the matching tag to the profile query.

* The offer's `minor` is a positive counter. Zero, a fraction or a value that
  is not a number is `invalid_offer`. A client accepts any higher minor and
  negotiates its own.
* `session_start` returns the negotiated `minor`. Pass it to `profile_start`
  as `minor`, where anything but a positive counter is `invalid_input`.
* The wire `join` carries `minor` in layers C, B and A, and the negotiation
  outlives a downgrade.
* Without `minor` in the offer the client never sends it, and none of the
  tolerance below applies.

With a negotiated minor, fields this version does not list are ignored and left
out of what the shell receives:

* in the offer, its refusal, its `secure` object, layers and their feature entries;
* in the profile and each of its entries: settings, their `deviceDefaults`,
  options, visibility rules, presets, actions, seats and gesture switches;
* in host control records, including a stream descriptor, the `gestures` of a
  [settings record](#host-settings-record), choices, object rows
  and their drag source, also while draining after a downgrade to C. A row's
  `drag` itself is known and still needs
  [drag continuity](#optional-drag-continuity).

A host control record whose type is neither in the [host table](#control) nor
`choices` or `objects`, is `audio` in an attempt without negotiated
[sound](#sound), or is `ending` in an attempt without negotiated
[aspect](#picture-shape), is also ignored, without an effect or a change of state,
if it follows the encoding rules, is at most 16,384 bytes and carries the
current `viewGeneration`. An older generation is `stale_generation` as for any
record. A missing, later or non-numeric generation, or a missing or non-string
type, is `invalid_control`. `profile_route` passes an unknown type on to the
control handle. A known type in the wrong phase, such as a second `seat` or a
`stream` before the seat, still ends the attempt.

A profile setting is left out of the returned definitions when its `scope`,
`group`, `type` or `applies` is a string this version does not know, when its
`impact` or `platforms` holds one, or when its `visibleWhen` names a left-out
setting, so a chain of dependents leaves together. Its key leaves every
preset's values, and a preset left with none is left out.

Settings and presets are all checked as sent, before any is left out, so a
malformed one refuses the profile. Only a new `type` limits that check: that
setting's `default`, its dependents' `visibleWhen.equals` and its preset values
must be present but may hold any JSON value, and the fields that would belong to
the type are ignored. A new platform word takes no part in the rule that a
dependency supports its dependent's platforms. A value of the wrong JSON type
is not an unknown word and is refused.

Nothing else relaxes. Known fields and words keep their checks, except a
`progress` record's [`stage`](#join-steps). The encoding rules, including
duplicate keys, size, depth and the 64-element limit, and the profile text rules
also cover what is ignored or left out, member names included. An `impact` or
`platforms` list keeps its length limit, new words counted. The limits of 64
settings and 6 presets count what the host sent.

## Control

Open one control WebSocket at `/client/session/control` for the attempt.
Keep it open during play. With [pairing](#ticket-and-session-handoff) this is
the socket already opened for admission before the full offer. The rules
below start with the ordinary join, after admission and player selection.
The shell calls `session_event` with `{viewGeneration, event}`. Every event has a `type` plus the fields below.
Use the generation returned by start, including on queued callbacks.
Process returned `effects` in array order. A `send` effect contains a
`message` object to serialize compactly as one control record. A failed
send, socket loss or invalid text encoding requires a disconnect event.
Never retry a send within the attempt.

The shell ends an attempt with `disconnect` when one of these limits passes:

* 30 s from the start (from `join` for a ticketed attempt) without a
  `progress` or `stream` record from the host.
* After `progress`: 120 s from the start (from `join` for a ticketed attempt)
  without a `stream` record. A host may
  first have to start a game for the player. Its own limits for that are normally
  shorter, and it answers `denied` with a reason when they pass. It sends
  `progress` before it starts that work.
* 30 s from `stream` without a first picture. The time spent before it does not
  count.

Every ordinary wire record in either direction contains `type` and `viewGeneration`
plus exactly the listed fields, subject to the [session minor](#session-minor)
for host records. Bind the generation to the connection.
It starts at 1 and increases on every successful start on this handle.
The server echoes it even before allocating an attempt ID.

| Shell event | Additional fields | Action |
| --- | --- | --- |
| `join` | `name` (display string) | Optionally include `seatId` on a B or A seat change, or `playerId` with negotiated [player selection](#player-selection) in any layer. Optionally include the [host language](#host-language) `lang` and, with negotiated [aspect](#picture-shape), `aspect`. Once after opening, send `join` with name, selected `layer`, `sessionVersion:1`, `streamVersion:24`, `shaderMode`, and the negotiated `minor` if any. The mode is `parametersOnly`, or `host` with negotiated [host shaders](#host-shaders). Both receivers must enforce this shader mode. With negotiated [WebTransport](#webtransport), also send `webTransport:true`. With negotiated [sound](#sound), also send `audio:true`. |
| `receive` | `text` | Decode one raw host record below after join. |
| `submitted` | `displayedRevision`, `streamId` with negotiated [stream identity](#optional-stream-identity) | Report actual receiver submission for this stream with its exact presentation revision. |
| `input` | `displayedRevision`, `action`, optional `inputEcho` | With access and a matching submission, send `input` with those fields plus `sequence` and `requestId`. |
| `settings` | `values` | With seat and access, send `settings` with the same values. |
| `audio` | `on` (boolean) | After a stream descriptor with [`audio`](#sound), send `audio` with `on`. Needs no access. |
| `aspect` | `aspect` (number, 0.25…5) | With negotiated [aspect](#picture-shape) after `stream`, send a changed ratio. Needs no access. |
| `fallback` | `layer` | Strict downgrade. Emit `{type:"discardAbove",layer}` to remove all higher state and stop its work. After join also send `fallback` with layer. |
| `leave` | none | Send `leave` with no additional fields if joined, then finish with reason `left`. |
| `disconnect` | none | Finish with reason `disconnected`. |

Host records pass through as typed shell effects after validation, except
where specified. Only `seat`, `stream` and `attempt` establish identity.
A replacement seat or stream requires a new attempt.

| Host type | Additional fields | Handling |
| --- | --- | --- |
| `progress` | `text` (display string), optional `stage` with a negotiated minor | Show [progress](#join-steps). |
| `denied` | `text` (display string), optional `code` with a negotiated minor, `reason` for a ticketed `screen-closed` denial | Report [refusal](#refusals) and terminate with `denied`. |
| `attempt` | `attemptId` (ID) | Retain internally. Repetition is harmless. A changed ID is invalid. |
| `seat` | `seatId` (ID), `playerId` (ID) with negotiated [player selection](#player-selection) | Assign once. Host owns routing. |
| `access` | `allowed` (boolean) | Initially false. Revocation emits release before access, cancels pending requests and allows continued viewing. |
| `stream` | `descriptor`, `presentationRevision` | Once after seat. Hand off to the shell's relay checks before receiver startup. |
| `ending` | `reason` (string) | With negotiated [aspect](#picture-shape), terminate with `presentation` when the reason is `presentation`, or `disconnected` for an unknown reason. |
| `settings` | `values`; see the [host settings record](#host-settings-record) | After seat, report host-effective values. |
| `audio` | `state` (`on`, `off` or `unavailable`) | After a stream descriptor with [`audio`](#sound). The answer to an `audio` record, or `unavailable` unasked. |
| `result` | `requestId`, `outcome`, `hostFrame` | Resolve one issued input. Outcome is `ok`, `refused` or `accessDenied`. Host frame is a counter, 4294967295 if unknown. Ignore duplicates and canceled results. |

With a ticket the [level and screen records](#levels-and-changes-during-play)
also belong to this table. Without a ticket the existing minor rules for
unknown records apply to them.

The host binds one presentation revision (a counter) to the stream for the
lifetime of this attempt. It sends the revision from the same ready host view
as the descriptor. Attach the generation and revision to that receiver's
submission callback. Never infer a revision from dimensions or callback order.
A host presentation change, including a resize or equal-size replacement,
invalidates that stream. Local window resizing alone does not change the host
revision. The host stops accepting input. Once the host has received a valid
ratio in `join` or an `aspect` message for this attempt (see
[picture shape](#picture-shape)), it sends
`{"type":"ending","viewGeneration":n,"reason":"presentation"}` as an ordinary
control message and waits up to 2 s for the client to close. A WebSocket close
reason cannot carry this signal across all relays and clients. The core
returns release and close effects with reason `presentation`. An unknown
reason is a lost connection. Until the host receives a valid ratio for this
attempt it sends no `ending` and closes control as before. Without `ending`,
the shell handles link loss as a disconnection. If the receiver reports a
change of picture size or a stream close with code `4000` and reason
`presentation` first, the shell immediately takes the same way back as for
`ending` with reason `presentation`. The later signal from that attempt has
no effect.

The shell starts a fresh attempt immediately after `presentation` and keeps
the last picture visible until the new one is drawn. It accepts no input in
between. With negotiated [player selection](#player-selection), the way back
for both a presentation change and a lost connection is first the same place,
then by name, then the player list. A manually chosen `seatId` still follows
the rule in [choices and selections](#choices-and-selections).

Descriptor fields are `url` and `resourceBase` (relay paths), `token` (ID),
`protocol:24` and `presentation:[width,height]` (each 1…99999). An optional boolean
`inputEcho` advertises receiver support and defaults to false. With negotiated
[WebTransport](#webtransport) it may also have `webTransport`, and with
negotiated [sound](#sound) `audio`. Only use the seat relay, or the
WebTransport address the client builds. The core checks field shape. The shell
handles endpoint policy.
Settings values are an object from setting IDs to booleans, finite numbers
or display strings. The host validates supported keys and values. Send only
effective changes after any required host-wide confirmation. Apply reconnect
and session settings at their respective boundaries.

After both the first submission and attempt ID, in either order, emit one
`send` of `firstFrame` with `attemptId`. A redraw or received packet cannot
establish submission. With negotiated [stream identity](#optional-stream-identity),
the receipt also includes `streamId`. If the receiver submits a picture from
a different stream within that attempt, send another `firstFrame` with the
new ID. Repeated submissions of the same stream need no receipt. If the attempt
ID arrives late, report the latest submitted stream. After fallback to C, omit
`streamId` from receipts. A host accepts an in-flight receipt that still has it.
The host counts one receipt per connection and attempt and retains the latest
reported stream ID.

### Join steps

A `progress` record may name the step of the join the host has reached in
`stage`: `seat` (finding the player a seat), `starting` (starting the player's
game), `joining` (entering the lobby) or `picture` (preparing the picture).
It needs a negotiated [session minor](#session-minor); without one the field is
unknown, as any other, and ends the attempt. With one, a value this version
does not know, or of the wrong JSON type, is left out of the effect and the
record stays valid. The effect passes on a valid `stage`. A host may send none.

### Host settings record

With a negotiated [session minor](#session-minor), a `settings` record may
also have the optional fields below. Without one, the record has `values` only.
The core accepts them in C, B and A, and they reach the shell with the record.
A malformed field is `invalid_control`.

| Field | Form | Meaning |
| --- | --- | --- |
| `unavailable` | 0…64 distinct setting IDs | These settings do nothing in this game now. The list replaces the earlier one. A record without it leaves that list in place. |
| `sharedScreen` | boolean | This player's settings also change a screen that others look at. A record without it leaves the earlier value. |
| `inUse` | boolean | Others already used this screen when the device joined it. A record without it says nothing. `false` means the same as absent. |
| `gestures` | `{oneTapActs, releaseClearsFocus, peekLift, dragLift, returnsCanceled}`, all required. The lifts are numbers from 0 to 4096 in presentation pixels, the rest booleans | How touch behaves on the host, and that the host reads [pointer marks](#input-and-recovery). It replaces the earlier one, and a record without it leaves that one in place. |
| `chosen` | 0…64 distinct setting IDs, each a key of this record's `values` | The player chose the values of these settings that apply `live`, given in `values`, with a control in the picture. A record without it says nothing. |

The members of `gestures` mean:

* `oneTapActs`: one tap on a target that can be used uses it, rather than
  focusing it first.
* `releaseClearsFocus`: lifting the finger takes the focus off the target.
* `peekLift` and `dragLift`: how far above the finger the host shows a target
  that is looked at, or dragged; 0 is not at all.
* `returnsCanceled`: the host puts a dragged target back when its release is
  marked `cancelled`.

A shell with a profile (B or A) passes every such record the control handle
hands it to [`host_settings`](../core/CONTRACT.md#the-hosts-record) on the
profile handle, with its `values`, and its `unavailable`, `gestures`, `inUse`
and `chosen` if it has them. The [gesture service](#the-hosts-gestures) obeys
`gestures`. The reply draws nothing, so after a record with `gestures` a shell
that has a view and access runs `gesture_sync`, which shows a change on a
still picture. The reply says what to show and which of the player's own
values the host is still to receive. Send a `send` that is not empty as the
`values` of a `settings` event, only while access is allowed. A refused event ends nothing:
the attempt goes on. The core returns such a value once and does not offer it
again. A shell keeps a `send` that it may not send yet and sends it when access
is allowed; a value that the player changes meanwhile replaces it.

Settings belong to the screen. When a device joins a screen already in use,
the host includes `inUse: true` in its initial settings record. The profile
drops all wishes for this join, including phone defaults and wishes
for settings the host reports later. The panel shows the host's values and the
device keeps its stored choices for the next time it joins a screen alone.
Every join or reconnect starts afresh. `inUse` needs no further negotiation
beyond the session minor. A client with a minor that does not know the field
ignores it.

A shell with a profile stores the reply's `chosen` as the player's choices for
the game, under the limits of a change in its own panel. It sends nothing for
them: the player's last act wins. A record that was on its way while the player
changed the same setting in the panel is older than that change. So from a
change of a key in its panel until the host has answered the `settings` event
that carried the latest value, also while that value is still to be sent, a
shell leaves the key out of the `chosen` it passes to `host_settings`: it stores
nothing and keeps what it holds. A stored wish that only waits to be sent is no
such change and gives way. In C there is no profile and nothing is stored.

A host answers each `settings` event with a `settings` record whose `values`
hold every key of the event, and does not call those keys `chosen` in that
record. A shell takes a record as the answer of the oldest event of which it
carries every key and calls none `chosen`, but never one with `unavailable`: such
a record tells everything unasked, as after access is given. An answer has no
`unavailable`. Any other record that answers nothing has only the keys whose
value changed or that are `chosen`. If one with a changed value of the same key
crosses the event, a shell takes it for the answer, and a `chosen` right behind it
is stored although the panel is newer; the live value still ends as the panel
asked. After a loss of access no answer is due. A stored wish that the player
picks again before the host has first reported the key is the core's to judge, as
nothing is sent for it.

A panel draws the reply's `state`, from which the core has already
[taken the unavailable settings](../core/CONTRACT.md#the-hosts-record). While
`sharedScreen` is true, a panel says that the player's settings also change the
shared screen, and does not present a `seat` setting as reaching this player
alone. The core does not act on this field.

### Input and recovery

Actions are closed objects with `kind` and the following additional fields.

| Kind | Fields |
| --- | --- |
| `move` | `x`, `y` in presentation pixels |
| `button` | `x`, `y`, `button` (`left`, `middle`, `right`), `pressed` (boolean) |
| `wheel` | `x`, `y`, `ticks` (+1 up or −1 down) |
| `key` | `key` (physical key ID using KeyboardEvent.code), `pressed` (boolean) |
| `pad` | `input` (device-neutral control ID such as `faceSouth` or `dpadUp`), `pressed` (boolean) |

The pad IDs are

* `faceSouth`, `faceEast`, `faceWest`, `faceNorth`
* `dpadUp`, `dpadDown`, `dpadLeft`, `dpadRight`
* `leftBumper`, `rightBumper`, `leftTrigger`, `rightTrigger`
* `select`, `start`
* `stickUp`, `stickDown`, `stickLeft`, `stickRight`, `stickPress` for the left stick
* `rightStickUp`, `rightStickDown`, `rightStickLeft`, `rightStickRight`, `rightStickPress` for the right stick.

The host maps pad IDs to game actions. For an unknown or unsupported ID
it returns a `result` with outcome `refused` and continues the session.
The client needs to take no further action on that result.

Pointer marks tell the host that a touch made an action, and who decided it.
`move` and `button` may have `pointer`: `touch` for a touch that the shell
forwards as it is, `touchGesture` for an action that the client's own gesture
handling decided. A `button` release with `pointer:"touchGesture"` may also
have `cancelled: true`, when a cancelled gesture causes it. Any other use of
these fields is `invalid_input`. Actions of a mouse, `wheel`, `key` and `pad`
have no mark.

A shell always passes the marks and never decides whether the host gets them.
The control handle sends `pointer` only once this view has received
`gestures` in a [host settings record](#host-settings-record), and `cancelled`
only while the last `gestures` has `returnsCanceled: true`. Otherwise it leaves
the field out of the message and sends the rest of the action. A new view
starts without `gestures`.
Only while a stats surface is visible and the receiver has granted an echo
run, the shell may attach a receiver-minted `inputEcho` to a button release.
This render-stream/24 tag contains `stream_id` (32 lowercase hex digits),
`run` and `seq` (positive integers through 9007199254740991). The core copies
a usable tag to the outgoing input message if the descriptor advertised
support. Ignore unusable tags without rejecting the input. When hidden,
stop the receiver run and omit tags. Action results remain independent.

Allocate sequence and request ID together starting at 1, increasing by one
per accepted action. Preserve sample order and request a result for every
sample, independently of metrics. The host checks seat ownership, access,
generation and displayed revision at enqueue and execution. Execute in
sequence order, reject repeats and gaps, and return results by request ID.
The shell may receive results out of order. Allow 64 unresolved requests per
view. The next unresolved input or counter overflow ends the attempt.
Both ends release held controls on access loss, leave or link loss, including
when queued actions are canceled.

Normal transitions return `{ok:true,effects:[...]}`. Terminal transitions
return `{ok:false,effects:[...]}`, ending with `{type:"release"}` and
`{type:"close",reason}`. Release is idempotent and balances any held
controls, clears capture and cancels local overrides. Close disposes the
receiver, sockets and all layer state. In addition to reasons above,
`invalid_control` covers malformed, unexpected or oversized host records,
and `overflow` covers input or outgoing message overflow. No partial record
is applied. Reconnect starts again with a fresh offer on the same handle,
a new connection, no access, empty pending set and a fresh receipt latch.

Local errors return `{error:code}` without effects. Start can report
`invalid_offer`, `incompatible_version`, `invalid_base`, `seat_unavailable`,
`already_active` or `generation_exhausted` (replace the handle after draining
callbacks). A [refused offer](#refusals) may also supply `code` and `text`.
Ignore `stale_generation` for inactive attempts, mismatched local
callbacks and older host views. A future host generation is invalid control.
Event errors include `wrong_phase`, `stale_revision` and `access_required`.
Malformed local arguments use the core's standard errors.

## Layer B data contracts

The host and both layered clients enable B by default. Set `COUCHCOOP_SESSION_B=0`
on the host, `COUCHCLIENT_SESSION_B=0` on the native client or
`VITE_COUCHCLIENT_SESSION_B=0` when building the web client to limit that
component to C. Players can still select live view only. A depends on B.
C has no profile, choice or movement traffic.
B adds no executable content.

Use the encoding rules above, including original UTF-8 bytes, exact fields,
duplicate detection, depth, ID and display limits. The two exceptions to the
16 KiB message limit are the profile artifact and full object messages.
All named IDs including instance, visual root, handle, group, seat and
action are opaque strings. Preserve bytes, case, leading zeros and values
above 2⁵³. Never parse them as numbers. Generations, frame numbers, local
times, sequence numbers, revisions and request IDs are counters. Start a new
attempt before wrap. Reset local tables on a new view.

### Profile schema 1

The complete profile is at most 65,536 bytes. For example,

```json
{
  "schema": 1,
  "settings": [],
  "presets": [],
  "actions": [{"id":"accept","label":"Accept","kind":"confirm"}],
  "seats": [{"id":"01","label":"One"}],
  "gestures": {"peek":true,"drag":true,"scroll":true}
}
```

* Validate settings (0…64) and presets (0…6) under format 3 of the
  [settings contract](../core/CONTRACT.md#settings), including defaults,
  preset values and visibility dependencies.
* With a negotiated [session minor](#session-minor), `scope` may also be `seat`,
  a setting of the player's own seat. Changing it needs no host confirmation; a
  change that also touches a `host` setting still asks, naming the `host` keys.
  `group` may also be `readability`, which shells list after `display`.
* With a minor, a setting of scope `seat` that applies `live` may have
  `deviceDefaults`, an object whose one known member, `phone`, is a value the
  setting accepts. On a phone, a setting with no valid stored value starts from
  it rather than from `default`. Presets and `visibleWhen` do not use it.
  A value that is not an object, a refused `phone`, and a known scope or timing
  that may not have the field refuse the profile. A new `scope` or `applies`
  word refuses nothing by itself: it
  [leaves the setting out](#session-minor). For a setting of a new `type`, the
  core checks only that `deviceDefaults` is an object.
* One profile serves every screen of a host, as a client reads it before it
  chooses a player. A setting whose start value differs between screens gives
  the usual one as `default`; the settings record after the join says what
  holds on this screen. A `default` alone never makes a client send a value.
* The key `still_particles` is reserved for one meaning in every game: a `bool`
  of scope `seat` that applies `live` and holds the particles which the game
  computes on its CPU, so the stream sends less data. The host warms them and then
  shows them without movement; particles that play once still end. Offering it
  is optional. It is on from the start in a game without a window and off in
  one with a window. It says nothing about effects that a device draws itself.
* A profile read without a minor accepts none of `seat`, `readability` and
  `deviceDefaults`.
* Actions and seats each contain 0…32 definitions in display order with
  unique IDs within that list and display labels. An action has exactly
  one kind, `trigger` (explicit button) or `confirm` (explicit button
  with precedence over a tap). Both invoke one opaque host action.
* Each gesture switch is boolean and gates the corresponding behavior.
  No gesture can change shell controls. Use literal text only. All profile
  strings obey the display byte and character rules in addition to field
  limits. Exclude slash, backslash and leading `..`. No URL, path,
  expression, binding program or chained operation fields are supported.

### Choices and selections

After seat allocation, host control record
`{type:"choices",viewGeneration,revision,actions,seats}` replaces both
availability lists. Each list is an array of distinct declared IDs.
Revision is positive and strictly increasing, including on refresh.
Publish unchanged active choices at least every 250 ms. A selection must
name a currently available ID of the corresponding kind at the exact
revision shown. Expire at age ≥500 ms on the shell monotonic clock.
Disable choices on access loss. The host owns authorization.

With B or A selected, extend the input action union by the two objects
`{kind:"seat",id,revision}` and `{kind:"action",id,revision}`. Use the
usual sequence, request ID, view, displayed revision and result. Validate
before send and revalidate availability, revision, age and permission at
host enqueue and execution. Return refusal for a stale choice. An accepted seat
change ends this attempt and requires a fresh view. On that new B or A
attempt, include the selected opaque `seatId` in the join event and wire
message alongside the unchanged player name. Recheck authorization and
availability at assignment. Deny an unavailable selection. Never silently
assign another seat, infer one from a display label or retry the selection
after downgrade to C. Without a selection omit the field. These extensions do
not replace auto-assignment or the host-rendered lobby. Reject both
shapes in C, including immediately after falling back to C. A selection
uses exactly the ID and positive revision returned by `profile_select`.
The control handle checks the selected layer and record shape. The shell
must obtain the selection from the current profile handle at send time.

### Objects and retained visuals

A host sends one full UTF-8 JSON message on control, up to 32,768 bytes,
at most 60 updates in any half-open 1,000 ms interval. Route B records to
the B decoder with their original bytes. Keep the C decoder's limit.
Refresh active state at least every 250 ms even with no picture changes.

```json
{
  "type":"objects", "viewGeneration":1, "sequence":1, "frame":7,
  "objects":[{
    "handle":"a", "generation":1, "instanceId":"9007199254740993",
    "parent":null, "group":"g", "order":3, "flags":15, "bits":0,
    "bounds":[0,0,30,40], "pose":[1,0,0,1,20,30],
    "focus":[0,0], "lift":[0,-12]
  }]
}
```

* Sequence is positive and strictly increasing per view. Gaps are legal.
  Frame is the exact host capture frame of the applied picture, 0…4294967294.
  Never substitute presentation revision, local render count or transaction
  sequence. Keep only the latest waiting snapshot. A snapshot whose picture
  has already been replaced still counts, up to eight pictures later, if
  every object it names had the same root and item generation in the last
  picture up to its frame as in the present one. Its poses are then those of
  the present picture. Only pictures since the last cancel, lost picture or
  new view count for this, and no frame older than that of the last accepted
  snapshot does. Discard any other missed frame, and leave the grant
  before it as it was. A late snapshot is no newer for that: its deadline
  runs from its receipt.
  Hold a future snapshot until that frame applies, for less than 500 ms
  from receipt. Preserve its original expiry deadline while waiting.
* The array has 0…64 entries. Each handle and each instance occurs once.
  Generation is positive. The host increments it on replacement or
  reparenting, including reuse after removal. Equal generations can
  refresh only the same handle, instance, parent, root and item generation.
  A timeout or resize alone ends the grant but permits fresh resolution
  of an unchanged identity. Retain the highest generation for each of up
  to 4,096 distinct handles per view, including removed handles. Reuse
  handle slots with increasing generations or begin a fresh view before
  exhausting this limit. Parent is null or another
  handle in this snapshot. The graph must be acyclic. Group is null or
  a shared ID for raising. Order and opaque bits are unsigned counters.
  Flags are a bit mask of visible (1), enabled (2), peekable (4) and
  draggable (8). Reject any other bits.
* Bounds are local [x,y,width,height] with positive extent. Pose is the
  global host affine [a,b,c,d,e,f] mapping (x,y) to (ax+cy+e,bx+dy+f)
  in presentation pixels. Focus and lift are additive presentation-space
  offsets [dx,dy]. Require finite binary32 geometry, finite transformed
  corners and a finite nonzero determinant with finite inverse. Apply
  those transform checks again to local overrides.
* Request receiver metadata `instance_id` and `mouse_filter`. At the
  applied frame, resolve each exact instance string to **one** retained
  visual root in this view. The receiver returns its opaque root ID and
  positive local item generation. Reject absent, multiple or shared roots.
  The receiver advances item generation on replacement, removal and reuse,
  reparenting or ancestor changes that invalidate the resolved subtree.
  Recheck on every applied transaction, including changes within a frame.
  The shell may compare the receiver’s root, item generation and pose with
  its last synchronization when using `gesture_same`.
  Keep a binding across later frames only with uninterrupted identity.
  Removal, ambiguity, reparenting, generation change or mismatch invalidates
  it immediately. Clear overrides and capture before accepting a new grant.
  Require a new full snapshot and fresh resolution to bind again.
* Reject a bad update atomically. It cannot refresh prior state. Check
  prior bindings independently of incoming updates. At 500 ms without a
  refresh, on resize, replacement or access loss, clear overrides, focus
  and capture and balance a sent press exactly once. A repeated cleanup
  has no input effect. Clear pending snapshots as well on invalidation.

### Continuing a drag on a fresh binding

Only negotiated views may include an optional `drag` member on an
object. Omit absent members. Its exact shape is
`{"id":"d1","held":false}`. Use a unique ID for each logical drag source
within the view. The host must retire that ID on replacement, loss of
permission, disappearance or uncertain identity. It may transfer the ID
once from an enabled draggable source to the **same** object held by the
host. A held row has `held:true`, flags 1 and a non-null group. It is
visible but unavailable for new picks. The marker grants no permission
to press, select another object or keep an old transform.

On a new applied picture, only an already pressed, dragging contact may
wait for this transfer. All interactive instances must still resolve
uniquely to their original roots. Only the dragged item generation may
advance. Revoke the old visual grant and prediction layout immediately.
Keep the physical pointer reserved until the original deadline at most.
Do not move a target, issue a new press or submit prediction while
waiting. A release or cancellation in the gap balances the press once
at its last checked position. No waiting period extends grant lifetime.

Resume only with a fresh, fully validated grant for the applied frame,
including one already waiting for that picture. Require the same drag ID,
handle, instance, root and group, the advanced receiver item generation
and a higher host generation. Retain capture for that pointer alone.
For this host-held phase use the current in-presentation pointer position
for moves and release, as for stream input. The disabled hitbox cannot
be used to start a new gesture. Loss of the held grant, expiry, invalid
geometry, access loss or interruption ends continuity. Ordinary cancellation
and release rules still apply. Without negotiated evidence, keep the
normal identity-change cancellation path.

### Draw, pick and input order

One writer per granted root. B owns input. A may replace B's pose once
per granted item for the current frame. Apply subtree overrides to the
retained hierarchy, composing ancestors once. Clip to the presentation
and inherited clips, excluding shell targets. Raise a group as a unit
above ordinary items. Ordinary grants retain the host's stacking, including
ties with ungranted siblings. Draw raised targets back to front in order
of ascending order then bytewise handle, retaining their descendants. Pick in
reverse draw order using the same transforms, visibility, clips and
receiver pointer filters. Shell targets win, then existing capture, then
the top visible enabled target. Inverse-map the initial hit into half-open
local bounds. Latch handle, generation, contact and prior focus. For the
receiver hit, map each drawn point through the inverse displayed pose then
the host pose.

1. Travel strictly over 8 logical pixels starts eligible drag even from
   peek. Otherwise an eligible hold peeks at 100 ms. Raise and apply lift.
   Releasing peek removes lift without clicking.
2. Explicit confirm takes precedence. An unfocused first tap hovers and
   arms the target on release. Measure the interval between tap releases.
   Swallow same-target taps before 200 ms from arming.
   At or after 200 ms allow one click. Prior focus outside debounce permits
   immediate click. A click sends one press and one release.
3. Before drag a second contact cancels tap or peek. With scroll enabled,
   begin scrolling at 16 logical pixels and emit one wheel tick per 56
   presentation pixels of vertical travel. During drag keep first capture.
   Deliver exactly one release for each forwarded press even on cancel.
4. Redraw locally without waiting for another picture. Redraw never reports
   submission, host success or a new frame. Metrics visibility has no role.

For prediction allocate a positive local gesture ID on down. Keep down,
focus, press, drag, crossing, release and cancel edges in order. Assign
each forwarded sample its input request ID **before** sending. Request an
outcome for every drag motion in order, without coalescing or retroactive
requests. Keep the mapping from (view, request ID) to gesture, edge,
handle and generation. Match out-of-order results to that mapping even
when they precede crossing classification. Ignore canceled or mismatched
identities. Retain the last 64 applied pictures with transaction sequence
and host frame. Settle against matching picture evidence at reply frame
plus one. Unknown frame (4294967295), missing evidence and redraw cannot
establish success. When the prediction queue fills, retire the layout and
continue ordinary gesture delivery. The independent control limit of 64
outstanding requests still applies.

### Receiver replay examples

The [shared replay traces](vectors/session/replay.json) use the rotated
descendant fixture from the [movement cases](vectors/session/movement.json).
Begin each case with a fresh fixture, all gestures enabled, no focus or
capture and the next picture withheld. Coordinates are presentation pixels.
Only a `picture` event advances the applied frame. Local redraw does not
submit a picture.

* Each transform applies one `offset` to the named group. Check back-to-front
  `order`, the top `pick` at `drawn`, its inverse `local` point and the
  corresponding host point `mapped`.
* Gesture inputs are `ms` from receipt, `event` and optional pointer position
  `at`, removed `handle` or shell interception `shell`. Use one pointer.
  Check the listed state fields after each event. A null value means
  cleared. `edges` lists all forwarded button transitions in order for
  that event, defaulting to none. Motion and hover are separate.
* Prediction events concern handle b, generation 1. Process them in array
  order. `send` allocates a request for each edge, including every motion.
  `crossing` classifies a prior motion and `matched` gives its outcome so
  far or null. `ignored` marks discarded replies. `settled` gives the
  crossing request IDs with matching outcome and applied picture evidence
  at this step. A settled refusal still means refusal.

In the rotated descendant case the local point (10,35)
of b draws at (45,30), also inside a. With equal order b wins. Translate
the group up 12 pixels and verify that (45,18) maps to (45,30) and that
both descendants and picking follow the same offset exactly once. At
99 ms a stationary hold has no lift. At 100 ms peek, release without
click, then repeat with 8 and 9 logical pixels of travel. Only the latter
starts drag. Remove b during drag and expect one release, including after
a repeated cancel. Withhold refresh and repeat at 499, 500 and 501 ms.


### Shared gesture service

Use a separate `profile_start` handle for the negotiated view. Give every
call below its `viewGeneration` and an integer `nowMs` on the same
monotonic clock. Dispatch in order on the shell thread.

* `profile_route` takes the original message `text` before control
  dispatch. For `route:"control"`, pass the unchanged text to the control
  handle. For `choices`, use `choices` and the absolute `expiresMs`. For
  `objects`, resolve the returned `ids` against the receiver when its
  `frame` applies. The core holds at most one waiting snapshot and keeps
  its original receipt deadline. An `ignored` record refreshes nothing.
  After an explicit downgrade from a joined profile, control ignores
  already in-flight, correctly shaped object and choice messages for the
  same view. A C-only connection never accepts them.
* `gesture_sync` takes the applied `picture` (`{frame,sequence}`, or
  null before apply), `priorRoots`, `priorPoses` and `nextRoots`. Resolve
  the first two lists for `activeIds` and the last for `pendingIds`.
  `recentRoots` and `recentPoses` do the same for the `ids` of the last
  `objects` record, for as long as no newer one comes. Without either of
  them, or with a pose of another root or item generation, a late record
  is discarded.
  Root rows contain `instanceId`, `root` and `itemGeneration`. Pose rows
  add the current global host affine `pose`, without local motion. Omit
  missing or ambiguous instances individually. Synchronize on arrival,
  every applied transaction, before picking, and on a scheduled deadline.
  Never treat redraw as a newly applied picture.
* `profile_same` takes `frame` and `sequence` instead of `text`. Use it only
  when the message is byte-for-byte equal to the last `objects` text that
  `profile_route` queued, except for those two top-level JSON integers (each
  occurring once), and fits the 32,768-byte limit. Choices and control records
  in between do not matter. `route:"same"` queues
  the stored record and ids with the new counters and receipt time. Keep the
  same pending and latest record ids in the shell. `ignored` has the usual
  counter and arrival-limit meaning. `full` leaves state untouched; route the
  original text in the same turn. Only an accepted, entirely writable grant at
  rest can use this call. A grant at its deadline requires full routing.
* `gesture_same` takes `picture` when the complete receiver poses of the
  granted objects (including root and item generation) compare equal to the
  last `gesture_sync`. `taken:true` advances the applied-picture history and
  accepts a waiting same-record when due, using its original receipt time and
  the usual late-picture and acceptance-rate limits. The shell clears its
  pending ids when the record is due. `taken:false` leaves state untouched;
  synchronize in full in the same turn. The core requires an active grant
  without a pointer, watch, predictor, outstanding outcome or stale host
  gestures, and refuses whenever full synchronization would give effects,
  change active ids or expire the grant. Synchronize in full for timers and
  pointer events. Forget both comparisons on cancellation, lost access,
  invalidation, view or seat change, and failed effects.
* `gesture_event` takes an `event`. A `down`, `move` or `up` carries a
  positive local `pointer`, `device` (`mouse` or `touch`), logical
  coordinates `logical`, presentation coordinates `at` and receiver
  `hit` (`{handle,local,drawn,mapped}` or null). Points are pairs.
  Pick the latched handle during capture, including outside its local
  bounds. While prediction is active, include `presentation` and preserve the
  receiver's `hit` for a captured touch even when its `mapped` point lies
  outside the presentation. Use null `at` outside the presentation. Send
  `tick` after synchronizing on the one-shot deadline. Send `cancel` with a `reason`
  for invalidation, including `accessLost` when access ends. Shell controls
  consume input first. Non-primary mouse buttons, keyboard, pad and
  unconsumed contacts retain the usual stream input path.

`gesture_sync` and `gesture_event` return `consumed`, `capture` (null or
`{pointer,handle,generation}`), `activeIds`, `pendingIds`, the earliest
absolute `nextMs` (null when idle), and ordered `effects`. Apply a
`replace` only at its exact `frame` and transaction `sequence`. Its full
`rows` table names each validated grant's identity, root, geometry, order,
flags, host pose, absolute `drawn` pose and `raised` state. On rejection
clear receiver overrides and cancel the gesture. Honor `clear`,
`capture` and `releasePointer` locally. Forward each `input` action through
the control handle without coalescing. In a profile started with a minor,
the `move` and `button` actions of a touch pointer carry the
[pointer mark](#input-and-recovery) `touchGesture`, and the release that a
cancelled gesture causes also carries `cancelled`. Mouse and `wheel` actions
have no mark, and the marks are no part of the predictor's input. Pass the
actions on unchanged. Before the socket send, give
`gesture_event` a `sent` event with the effect's local `token` and the
allocated `requestId`. Forward each `result` with its `requestId`,
`outcome` and `hostFrame`. A `settled` entry pairs that reply with an
applied picture at the following frame. It does not report gameplay
success or count as a submission. After access loss the host owns the
wire release and the shell performs only local cleanup.

The [gesture vectors](vectors/session/gestures.json) replay these calls
in all three bindings against the [shared traces](vectors/session/replay.json).
The [same-record vectors](vectors/session/same.json) exercise the two small calls.

#### The host's gestures

Once [`host_settings`](../core/CONTRACT.md#the-hosts-record) has given the
profile handle the `gestures` of a
[host settings record](#host-settings-record), the service obeys them as
follows for touch. Until then the rules above hold unchanged.
`returnsCanceled` is the control handle's.

* `oneTapActs: true`: a tap on a target that is not focused sends its `move`,
  then press and release, all at the place where the finger was lifted, and
  leaves nothing focused. A focused target acts as above.
* `releaseClearsFocus: true`: the release that ends a peek clears the focus
  and then sends one `move` to the middle of the presentation, taken from the
  event's `presentation`. An event without one sends no move and still clears.
  A tap that focuses is no peek and keeps its focus.
* `peekLift` and `dragLift`: a peek is drawn `peekLift` above its place and a
  drag `dragLift` above the finger, straight up, instead of the row's `lift`.
  0 is no lift. A mouse drag has no lift, because the host lifts only for
  touch.
* The lift is only drawn, and the host gets the finger's place. A captured
  touch needs no `hit` from the moment it peeks or has moved more than 8
  logical pixels. The moves and the release of its drag carry the event's
  `at`, given an `at` inside the presentation and the still eligible target. A
  lost contact, a null `at` or a target that is gone cancels. The press keeps
  the place where the finger came down, also after a peek. A hold past its peek
  time counts as a peek here even before the tick, and a release without a
  `hit` is never a tap. An event without a valid `hit`, and a drag's move or
  release, also need the `presentation`. Mouse drags map as above.

A change applies to what is drawn and to the next release. A gesture in
progress goes on. The next `gesture_sync` or pointer `gesture_event` draws it.
The `move`, press and release that these rules send are marked
`touchGesture`. A change also retires a predictor batch in flight, but not the
layout. The [predictor's input](#input-layout) carries the `dragLift`.

## Layer A predictor ABI 1

A predictor can suggest visual overrides for a single applied picture.
B continues to own picking, capture, input, settings and action results.
The two shells use the same module bytes, little-endian messages and
validation rules. Keep A disabled unless the installed client supplies
both admission and execution. Compatible native and web clients enable A
by default. Set `COUCHCLIENT_SESSION_A=0` on the native client or
`VITE_COUCHCLIENT_SESSION_A=0` when building the web client to limit it to
B when B is enabled. On failure restore B immediately and discard the
guest and its overrides. A redraw never counts as a picture.

### Module and execution

Validate the exact offered bytes before instantiation. The module is at
most 524,288 bytes. Use WebAssembly 1.0 with sign extension, saturating
float-to-integer conversion and bulk memory. Require exactly two exports,
`memory` (the sole defined memory at index 0) and `step(i32) -> i32`.
Memory is unshared, 32-bit, with identical declared minimum and maximum
of 1…64 standard 65,536-byte pages. Reject imports, a start function,
tables, element segments and every `memory.grow` instruction, including
inside uncalled functions. Validate instructions as Wasm, including type
and index checks. No host functions, system access or input synthesis.

| Byte range | Use |
| --- | --- |
| [0, 32768) | Input snapshot, starting at 0 |
| [32768, 40960) | Output batch, starting at 32768 |
| [40960, memory size) | Guest stack and private data |

Active data segments must fit entirely in the last region. Keep no
shell state or references inside guest memory. Retain the submitted
snapshot separately. Copy the exact input bytes to offset 0, then call
`step(input_len)` with their byte length. The result is the output byte
length. Reject a negative value or a length above 8192 before copying.
Copy just that many bytes from 32768. Messages contain no pointers,
variable offsets or trailing padding. Never use guest memory to recover
the submitted snapshot, grants or application identity.

Use a dedicated browser worker with a shell watchdog or a native
background interpreter. Allow 1 second for startup. Never wait for
the guest on the render thread. Keep at most one job in flight.
Each job contains one to eight ordinary ABI calls on the same instance.
Run them in order, resetting native fuel to 100,000 for each call.
Return one output per input in the same order under a single 32 ms
deadline for the entire job. A trap, fuel exhaustion, invalid length
or incomplete reply fails the whole job. Preserve ordered unsent
evidence within the bounded queues. Drop stale replies. On counter
exhaustion, timeout, trap or invalid output, terminate the worker or
discard the fuel-bounded instance and continue B without interrupting
input.

On the web, retain the verified module bytes for the attempt. When the
page becomes hidden, terminate the worker, cancel its watchdog, discard
pending work and send the gesture service a `cancel` with reason
`suspended`. This retires the layout and keeps A available. If startup
is requested while hidden, wait for visibility. On return to visibility,
start one worker from the retained bytes with the usual one-second
startup deadline. Ignore callbacks from the old worker. Wait for readiness
before taking another job. A visible failure permanently ends prediction
for this attempt. So does `pagehide`. Never restart after failure or disposal.

### Input layout

All fields are little-endian unsigned 32-bit words except geometry,
which uses finite IEEE 754 binary32. Offsets below are bytes relative
to the beginning of each row. IDs are local to this session. Reserve 0
for absent references. Preserve exact receiver and instance strings
outside the guest and issue numeric IDs without truncating or hashing
them. Restart before a counter wraps. The host frame 4294967295 denotes
unknown and is legal only in replies.

| Header offset | Field |
| --- | --- |
| 0 | ABI version 1 |
| 4, 8, 12 | Positive view generation, layout revision and call sequence |
| 16, 20 | Applied transaction sequence and exact host capture frame |
| 24 | Monotonic elapsed milliseconds at submission (latest sample time for a replay input) |
| 28, 32 | Positive viewport width and height in presentation pixels |
| 36 | Available operations, plus 16 if redraw is supported |
| 40, 44, 48, 52 | Object, event, reply and picture record counts |
| 56, 60 | Two zero words |

Each count is 0…64. The following sections are packed in order
immediately after the 64-byte header. The exact length is
`64 + 112*objects + 48*events + 24*replies + 24*pictures` bytes, at
most 13,376. Validate counts before computing offsets. Reject unknown
flags, operations and enumeration values. Opaque game and evidence
bits have no shell-defined interpretation.

| Row | Offsets | Fields |
| --- | --- | --- |
| Object | 0, 4, 8, 12, 16 | Handle, generation, parent handle or 0, root, group or 0 |
| | 20, 24, 28 | Draw order, B object flags, opaque game bits |
| | 32, 48, 72 | Local bounds xywh, host affine[6], drawn affine[6] |
| | 96, 104 | Focus xy and lift xy |
| Event | 0, 4, 8, 12 | Gesture ID, pointer ID, edge kind, request ID or 0 |
| | 16, 20, 24 | Handle and generation (both 0 if absent), elapsed ms |
| | 28, 36, 44 | Drawn xy, mapped xy, event flags |
| Reply | 0, 4, 8, 12, 16, 20 | Gesture ID, request ID, edge kind, outcome, host frame, elapsed ms |
| Picture | 0, 4, 8, 12, 16, 20 | Applied transaction sequence, frame, handle, generation, parent or 0, opaque evidence bits |

The lift xy of an object is its row's `lift`. With the
[host's gestures](#the-hosts-gestures) it is `[0, -dragLift]` for every row
whose own `lift` is not zero, whatever the pointer, also for a row that the
host holds. A zero lift stays zero. Layout revision, version and events are
not affected.

Objects are the grants for that input's geometry table. A replay input
uses the table captured with its samples. The live snapshot uses the
current B grants. Use one row per bound handle, with a positive generation
and unique positive root. Parents form an acyclic graph within this table.
Apply B's geometry rules to both affines.

Edge kinds are down (1), focus (2), press (3), drag start (4), ordered
drag sample (5), release (6) and cancel (7). Flags are mouse (1),
focused (2), peeking (4) and dragging (8). Emit events in nondecreasing
time order, including multiple samples at the same millisecond. All
event and reply times are at most the header time. For prediction drags,
assign the request ID before sending each sample, even with metrics
hidden. Preserve every sample until consumed or until its layout is
retired. The guest classifies crossings from those samples. Never
request an outcome retroactively.

Reply outcomes are ok (1), refused (2) and accessDenied (3). Match by
gesture and request even if the reply arrived first. Request IDs are
unique within each section except the absent event ID 0. Keep the last
64 applied pictures in the shell and send only relevant records. Use
the applied picture at the reply frame plus one for reconciliation.
A picture the shell skipped has the frame of its record and a free
sequence below the next one's, so sequences always rise. If none is free,
its row is left out, and the next picture's row stands for it.
Historical events and pictures can reference retired handles and grant
no authority to draw them. Evidence overflow retires the layout without
losing normal gesture delivery.

### Output layout

The first 24 bytes echo the six input identity words exactly. The
command count at byte 24 is 0…64, and the redraw word at byte 28 is
0 or 1. Require the redraw capability for 1. The exact length is
`32 + 40*count`, at most 2592 bytes. Each 40-byte command has the
following layout.

| Offset | Field |
| --- | --- |
| 0, 4 | Current object handle and generation |
| 8 | Nonempty subset of authorized operations |
| 12 | Highlight palette index |
| 16 | Absolute presentation affine[6] |

Transform (1), raise (2) and highlight (4) may combine. Reset (8) must
appear alone and removes the guest override. Supply the identity affine
`[1,0,0,1,0,0]` when transform is absent. Use B's transform, inverse
and corner checks. Palette is 1…255 for highlight and 0 otherwise.
Advertise only operations the receiver can apply. Each handle may
occur once. Check every command against the original grants, then use
the batch only while all identities and authorizations remain current.
One invalid command rejects the entire batch, including redraw.

### Shared validation calls

Use the stateless calls below with two hexadecimal digits per byte,
without prefixes or separators. Keep the original input, bindings and
current identity in the shell. No field of the current identity comes
from the guest.

* `guest_preflight` accepts `{module}` and returns `{ok:boolean}`.
* `guest_snapshot` accepts `{input,bindings}`. It returns `{ok:true}`
  or `invalid_input`. Validate before sending the snapshot.
* `guest_batch` accepts `{input,bindings,output,current}`. Current is
  `{viewGeneration,layout,call,sequence,frame,bindings}`. Use the latest
  applied transaction and frame, the outstanding call and freshly
  checked B bindings. A changed identity, revoked permission or replaced
  visual yields `stale_picture`. Invalid guest bytes for a current call
  yield `invalid_batch`. Success returns `{ok:true,redraw,commands}`
  with a Boolean redraw and rows `{handle,generation,ops,palette,pose}`.

Each binding has numeric `handle`, `generation`, `parent`, `root`
matching the object, exact string `instanceId` and `visual` (the B
receiver root), positive `itemGeneration` and `ops` (the authorized
subset of header operation bits 1, 2, 4 and 8, possibly empty). Compare
bindings by handle independent of row order. A layout change, including
resize, advances the layout revision.

The [module vectors](vectors/session/guest-module.json) include a
`conformance` guest that copies the six identity words and writes an
empty batch with redraw off. Its exact input and expected output are
in the [batch vectors](vectors/session/guest-batch.json). The
[snapshot vectors](vectors/session/guest-snapshot.json) include all
four sections at maximum size.

### Prediction handoff

After selecting A, use the profile's normal `gesture_event` handle for
prediction. Keep the same monotonic clock, view generation and pointer
IDs. Send `{type:"prediction_start",presentation:[width,height]}` before
the first picture sync. An earlier queued update retains its original
arrival deadline. Access loss, invalidation and resize retire the current
layout, as does a cancel with reason `suspended`. Start again with new
dimensions from the new attempt's stream descriptor if the host presentation
changes. For a captured touch, the core uses B's ordinary mapping, including
its lifted pose where applicable, and checks the resulting point against the
presentation. A drag starting on a predicted target uses the ordinary down
grab if its local point is inside the card, so the same finger path yields
the same host coordinates in both layers.

In an A snapshot an ungrouped object with flags 0 or 1 supplies read-only
drawing evidence. Resolve `pendingIds` together on the displayed picture.
`activeIds` contains the interactive table and `evidenceIds` the objects
for the receiver's subtree bounds query. The latter never enter movement
or picking. Their snapshot pose is identity, their bounds are presentation
pixels and their authorized operations are zero. A missing required
rectangle at an event that needs geometry retires the layout. A missing
rectangle at submission delays the job. Both roles share one generation and binding
history for the view, including after downgrade. Switching roles requires
a higher generation. Game bits remain opaque. A B-only connection keeps
its existing grant semantics.

1. After synchronizing, include the current `bounds` for `evidenceIds` on
   each A pointer down, move and up. These are the same receiver rows used
   for `prediction_take`. Keep ordered samples with the geometry table
   captured at each event that requires bounds. Extend the open segment
   only when the complete host and receiver table is equal, including
   bindings, rectangles, flags, opaque bits, order, group, parent, poses
   and offsets. Compare numeric values including their sign bits, regardless
   of equivalent JSON number spellings. Only the local drawn pose may differ.
   Seal the segment when the table changes. Focus and cancel events need no
   bounds and join the open segment or wait for the next table. When they join
   a segment, they advance its time and preserve its captured picture and table.

   If an event lacks required bounds, any pending evidence queue is full,
   a ninth input would be required, or an identity dictionary is full,
   retire the layout. Clear queued samples, replies, requests, pictures,
   identity mappings, predicted overrides and outstanding completion
   identity. Advance the layout revision if it has been submitted to the
   guest. Keep current grants and physical pointer capture. After backlog
   retirement, wait for a later ready `prediction_take` before recording
   again. While unanchored, record no prediction samples.

   A new down with complete bounds can start prediction. An unanchored held
   drag with a valid grant and complete bounds can restart on an actual
   move. First record a local down anchor with request ID zero, using the
   original mapped grab and last checked drawn point. The drag start
   carries the motion request. No wire press is synthesized. Allow at
   most four such re-anchors per gesture, and reset the allowance on the
   next down. Release and cancel while unanchored still balance the wire
   press.

   On a new picture, if the unexpired interactive grant resolves completely
   to the same unique roots and instances, with at least one receiver item
   generation increasing and none decreasing, revoke the grant and retire
   the prediction layout. Balance any sent press once unless a verified
   drag handoff preserves capture. Resuming requires a fresh full grant
   with valid generations and follows the same anchor rule. Retirement
   cannot clear a genuine predictor failure. A waiting full snapshot with
   invalid binding evidence does not disturb the prior prediction grant
   or extend its deadline.

   Process each input effect's `sent` binding before writing its control
   message. No `sent` call produces effects. Continue delivering `result`
   records even while the runner is busy.
2. Synchronize the displayed picture. Only when the runner is ready,
   at most once per render tick, issue `{type:"prediction_take",bounds}`
   with the bound rows for `evidenceIds`. Each has `instanceId`, `root`,
   `itemGeneration` and `bounds`. Missing rectangles at submission or an
   event awaiting its `sent` binding delay the job and preserve queued
   evidence.

   The response may contain a `snapshot:{input,bindings}` for the live
   picture, accompanied by a nonempty `replay:[{input,bindings},...]`.
   Run the replay inputs in order before the snapshot, as a single job.
   The open segment joins the snapshot if its table still matches.
   Otherwise seal it too and submit the live snapshot with no events.
   Each replay entry uses the table, including drawn rows, and picture of
   its latest sample that captured geometry. Its time follows its latest
   sample, including focus and cancel events. The snapshot uses the displayed
   picture, its current published drawn rows and submission time even when
   it carries samples. It alone carries results and picture records. Each
   input has its own call number within the same layout. Count the snapshot
   toward the eight-input limit.

   Validate all inputs with `guest_snapshot` before dispatching any of
   them. Retain each submitted input and its private bindings outside
   guest memory. For each replay output, call `guest_batch` with that
   entry's input and bindings. Construct `current` from the six fields
   in the shared validation contract, using the five identity words at
   input offsets 4 through 20 and that entry's bindings. Do this even
   when the live picture has changed or disappeared. Any replay error
   ends A. Discard replay commands and redraw requests. Only the last
   batch can reach `prediction_apply`. Invalid input or failure to submit
   also ends A.
   With no snapshot, wait for another tick. With ordinary native polling,
   take the snapshot after the receiver has finished processing the tick
   and applied any new picture.
3. To validate a completion synchronize again and issue
   `{type:"prediction_current"}`. Current identifies only the live
   snapshot. A null `current` discards stale work, including replies
   overtaken by input or any change to the read-only table, even opaque
   bits alone. Otherwise supply `current` to `guest_batch` with the
   snapshot and its output. Replay identities cannot match the current
   call. Feed the validated snapshot result back immediately with
   `{type:"prediction_apply",batch}`. A complete batch replaces the
   previous overrides for this picture. Reset or omission restores B.
   The supported commands are transform, raise and exclusive reset.
   Redraw requests another tick without creating picture evidence.
   The native shell checks for a reply once at pre-draw and can check
   again at the start of the next tick. The pre-draw check only consumes
   replies. Submission stays on the tick path.
4. On `predictionFallback:true`, process the ordinary effects first.
   Its sibling `predictionReason` is one of `limit` (counter exhaustion),
   `invariant` (invalid core evidence or state) or `invalid_batch` (invalid
   predicted write set). Retain the last failure code locally on the
   profile (`prediction_reason` on native, `predictionReason` on web).
   Use the core reason when supplied and the local failure code otherwise.
   Never log or transmit it. On that signal, runner failure or rejected
   predicted replacement, dispose the runner, issue `{type:"prediction_stop"}`,
   process its restore and downgrade to B. A failed B restore follows
   normal receiver failure handling. Switching off A alone never synthesizes a press or
   releases a held pointer.

The pending event, request and reply queues each hold 64 rows. The
picture ring retains only matched, applied evidence for the gesture
target and permits at most 64 unsent pictures. A refresh of the same
transaction cannot record a second picture. Identity dictionaries each
hold at most 4,096 entries per layout.

## Shared screen checks

After layer C, every `scripts/test-session.sh --through C|B|A` run checks
multiple clients on one screen. Set `SESSION_PREDICTOR_WASM` and
`SESSION_PREDICTOR_REPLAY` even for `--through C`. The mixed pair includes
a native client on A and a browser on B.

To run these checks alone, build the [session host](../shell/README.md#joint-session-suite)
first and run `scripts/test-session-joint.sh`. It stages the clients once
and queues four jobs. Pass one or more names to select a subset.

- `pairs` checks each native and web pairing on the host view and a seat.
- `events` checks drag release, settings, sound and reconnect. The remaining
  receiver's longest picture gap may exceed its own calm gap by up to
  100 ms. A failed gap comparison gets one repeat.
- `six` checks six simultaneous streams and six taps on one seat.
- `layers` checks B beside C and A beside B on a seat, including stream IDs
  on the picture receipts.

For a negative check, `--inject stop` freezes picture processing on the
remaining receiver and should fail both reconnect comparisons.
`--inject release` adds a release-all event to a copy of the host trace
when the idle device leaves and should fail only the other device's drag.
