# Host discovery and saved hosts

The native shell lists nearby hosts while the hosts screen is visible. It finds them with its
probes and, on Android and Linux, by their [announcements](#announcements). Select a nearby or saved
host, or use **Host address**. Use **Forget** to remove a saved entry.

## Layered sessions

Discovery suggests HTTP addresses. The layered client only shows suggestions that meet the
[session transport rules](session.md#transport-and-host-identity). It accepts canonical IPv4
addresses in `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16` and
`100.64.0.0/10`, plus `127.0.0.1`, which `localhost` also means. Type `192.168.1.5:13337` or
just `192.168.1.5` for the default port, or [the PC's name](session.md#names-of-the-pc).
An explicit `http://` defaults to port 80. All other addresses need `https://`, which defaults
to port 443. Put brackets around an IPv6 address.

Selecting a nearby or saved host, scanning its code or pressing **Connect** requests its offer.
HTTP rows are marked **Unencrypted local connection**. The app repeats the warning while
connecting and in Settings, including when [automatic join](../shell/README.md#choose-a-player)
skips player selection. Extra controls are available over HTTP, and prediction requires HTTPS.
A failed HTTPS connection never switches to HTTP.

## When a host does not answer

The layered client looks for the cause beside the connection attempt and leaves the attempt's
requests as they are. The check starts 1 s after the player selects a host, or at once if the
attempt fails first. It resolves an HTTPS host name, then opens a TCP connection to the port,
sends the discovery request to that address on UDP ports 13337 to 13340 and, where the system
allows, pings it. For a saved HTTP host with a name or an identifier, it also runs discovery. The probes take at
most 4.5 s, and the check has a cause 6 s after the selection. An offer cancels it. A host outside
every subnet of this device that has answered nothing is not waited for longer than 1.5 s. The
discovery replies that have arrived by the end of the probes are read, and no later ones are waited
for. A name lookup that outlasts its check keeps its place in the engine's resolver queue until the
engine is done with it, so that its answer cannot go to another name.

While the attempt is still running at 6 s, the connecting view says **Still trying.** and the
cause. For `other_network` with a host outside every subnet of this device, the help view below
opens instead, as soon as the probes are done and no sooner than 3 s after the selection. The
attempt goes on behind it, and the view says **Still trying to connect.** A success closes the
view and goes on as from the connecting view. A failure with the same cause removes only that
line, and one with another cause presents the view anew. **Try again** ends the running attempt
and starts another, and **Back** ends it. A button, key or stick still held on the view when it
closes does nothing on what follows until it is let go.

A failed attempt opens the help view with the cause, one next step, **Try again**,
**Back**, and the evidence under **Details** with **Copy report**. The report holds no player,
host or network name and no file path, and goes only to the clipboard. A host chosen by name
appears in it as the address that was checked. No button changes HTTPS to HTTP. A host that
needs another client or a seat choice, or whose offer is refused, returns to the hosts screen
with its own message.

The words are for a player who knows nothing about networks. For `other_network` the view sets
this device's address above the game's, marks the first of the leading three numbers that
differs, and names it for screen readers. A VPN's address says nothing about the network the
device is on, so the Wi-Fi or cable address stands in for it. The details and the report name the
same address, and the route's address on a line of its own when it is another one.

On Android the main button opens the system's Wi-Fi page, and on the way back the focus is on
**Try again**. An attempt that was still running starts again by itself, as after any return to the
app, and the view stays open. If the new check finds another cause, the view closes and the
connecting view shows it. After an attempt that has ended, nothing starts by itself. A request
that fails while the probes still run has ended: the line goes at once, and the view gives the
cause when the check has it.

A certain cause is stated as a fact, and any other says "may" or "probably". An IPv6 address, or a name with
several addresses or an IPv6 one, is not probed. "No reply" below means no discovery reply and
no ping reply. A link is local when the address is in the subnet of an interface other than a
VPN or mobile data, and the route to it does not leave through a VPN.

| Code | Evidence | Certain |
| --- | --- | --- |
| `no_network` | No connection, no discovery reply for another port, and no interface but mobile data. Not for a host in 100.64.0.0/10 | Yes |
| `other_network` | Not on a local link, no connection, no reply, and not `vpn`. A VPN may be on | No |
| `vpn` | As `other_network`, but a Wi-Fi or cable subnet holds the address and the route leaves through a VPN | No |
| `nothing_there` | Local link, the address is reported unreachable, no reply | No |
| `not_listening` | The connection is refused | Yes |
| `other_port` | A discovery reply from the address names another port. HTTP only, and not while the game announces the chosen port and the connection times out | Yes |
| `blocked` | Local link, the connection times out, and there is a reply or, on Linux and Android, 4 s of silence | No |
| `moved` | Discovery finds the saved host's [identifier](#host-identifier), or where there is none its name, at another address. Neither proves identity | No |
| `os_denied` | The system does not allow the connection | Yes |
| `tls` | The request's TLS handshake fails | No |
| `game_refused` | The offer request is answered with HTTP 403, 429 or 5xx | Yes |
| `not_a_host` | Any other reply that is not an offer, including a redirect or an oversized body with another status | Yes |
| `name_not_found` | The host name does not resolve | Yes |
| `reachable` | The connection opens, but the request gets no offer | Yes |
| `unknown` | None of the above, or no probe or no finished check. The request's error is shown | No |

A host in 100.64.0.0/10, which VPNs such as Tailscale hand out, need not be on this device's
network, and its silence says nothing about Wi-Fi. Where it would be `other_network` or
`no_network` it is `unknown`, and `unknown` for such a host advises only to check that the game
is open and to use the address it shows now.

An announcement from the probed address and port counts as an answer too. A connection that then
times out is `blocked`, on a local link or not, unless the code is `vpn` or a certain one other than
`other_port`: the reply is then another game's on the same computer.

The request's own evidence (`tls`, `game_refused`, `not_a_host`, a name that does not resolve)
replaces what the probes found. `moved` then replaces any cause except `reachable`, `other_port`,
`os_denied`, `no_network`, `tls` and `game_refused`. The probe facts behind the other codes are
replayed from [the verdict vectors](vectors/net/verdicts.json).

The web client cannot probe. [Its failed check](session.md#a-failed-check) says less, in the same words.

## Discovery protocol v1

Every message is one UDP datagram holding a JSON object in UTF-8, with `t` for its type and
`v` 1. A host answers a client's probe, announces itself, and hears of a failed connection.

The client sends one UDP datagram per target every second from an ephemeral port with broadcast enabled.
The datagram contains exactly these UTF-8 bytes, with no newline or terminating NUL.

```json
{"t":"couchcoop-discover","v":1}
```

The default targets are `255.255.255.255` on UDP ports 13337, 13338, 13339 and 13340. A host listens for
discovery on its browser port. It starts at 13337 by default and tries higher ports when that port
is taken. Probing the first four ports lets the client find hosts that moved to one of the next three.

A host unicasts a UTF-8 JSON reply to the probe's source address and port.

```json
{"t":"couchcoop-host","v":1,"host":"192.168.1.5","port":13338,"url":null,"name":"Living room"}
```

The client accepts a JSON object with these fields.

| Field | Required value |
| --- | --- |
| `t` | The string `couchcoop-host` |
| `v` | The JSON integer `1` |
| `host` | An IP address or host name supplied as a non-empty string of up to 253 characters |
| `port` | A JSON integer from 1 through 65535 |
| `url`, `name` | JSON null or a string of up to 512 characters each |

A reply may also carry `id`, the [host's identifier](#host-identifier). A reply without `id`, or
with one of another form, is accepted without it.

Integers use digits without a decimal point or exponent and may have at most 32 digits.
The client accepts replies up to 16,384 bytes with at most 16 levels of JSON objects or arrays.
A JSON escape for NUL (backslash followed by `u0000`) makes a reply invalid.
A literal backslash followed by the text `u0000` is allowed. The client ignores and counts invalid replies.
The client connects using the advertised host and port. The URL and name are advisory.
A reader ignores fields it does not know.

Discovery reports hosts by their HTTP origin, including an explicit port and brackets around an
IPv6 address, for example `http://[2001:db8::10]:13338`. An advertised host must form a valid legacy
HTTP origin. The layered hosts screen applies the additional IPv4 rule above.
Discovery emits `host_found` once per origin, and each valid
repeat refreshes that origin's last-seen time. An announcement counts as a reply does, so a host
that is found both ways is listed once. After 10 seconds without a reply or an announcement for an
origin, discovery emits `host_lost`.

### Host identifier

`id` is 32 lowercase hexadecimal digits. A host picks it at random once per installation, keeps it
with its settings and never derives it from hardware or accounts. It is a hint for finding a game
again, not proof of identity.

For the `moved` cause, a found host that has an `id` is compared with a saved `id` by that alone,
whatever the names. Where the saved host or the found one has no `id`, the names are compared, and
a match by `id` comes before a match by name. The new address is offered with a button and never
followed by itself.

### Announcements

A firewall can stop a client's probe from reaching a host that can still send. While discovery
runs on the host, it announces itself every 2 s from one bound socket per LAN adapter, to UDP port
13336 at `255.255.255.255` and at each adapter's directed broadcast address.

```json
{"t":"couchcoop-announce","v":1,"id":"0123456789abcdef0123456789abcdef","host":"192.168.1.5","port":13337,"name":"Living room"}
```

An announcement is shorter than 512 bytes and has every field above. `t` is
`couchcoop-announce`, `id` is the host's identifier, and `v`, `host`, `port` and `name` follow the
reply's rules. The native client listens on Android and Linux only, because a listening socket on
Windows could raise a firewall prompt. It counts an announcement only when `host` is the address
the datagram came from, and keeps at most 32 announced hosts, each for 10 s. Further hosts are
ignored until one of those expires. A port that another program holds is no error.

The client listens while the hosts screen shows, while an attempt is pending and while the help
view of an attempt shows, and while trouble messages are still to be sent. It stops once a session
is connected and while the app is in the background, and listens again when one of those holds. On
Android it holds a multicast lock only while it listens, which needs the `CHANGE_WIFI_MULTICAST_STATE` permission.

### Trouble messages

A client tells a host that announces itself when a connection to it failed. It sends this to the
source address and port of the last announcement, from the socket that heard it, so the source
port is 13336. A firewall on the host may let that through as the answer to its own announcement,
and drop a message sent from another port.

```json
{"t":"couchcoop-trouble","v":1,"id":"0123456789abcdef0123456789abcdef","port":13337,"code":"timeout"}
```

The message is shorter than 512 bytes. `id` and `port` are those of the announcement, and `code`
is `timeout` or `refused`. It holds no free text and no names. The client sends it only after a
TCP connection to that address and port, made for an attempt that the player started, has failed
in that way, and only if an announcement from there is less than 10 s old when that failure is
found. It sends it three times, 1 s apart, once per attempt, and the announcement expiring
meanwhile does not cut the three short. A host answers nothing to a trouble message, so the message
cannot be used to amplify traffic.

The evidence is the TCP probe of [the connection check](#when-a-host-does-not-answer) alone. The
offer request is none, but an HTTP answer to it, or a connection of it that broke after it was
made, shows that the connection was made: the attempt then has nothing to report. Leaving the
help view, going back and a new attempt do not cut the three messages short. A connection to that
address and going to the background do. A reconnect that the client starts by itself sends none.

The web client receives no announcements and sends no trouble messages, as a page has no UDP.
[The message vectors](vectors/net/announce.json) hold accepted and refused examples.

## Saved hosts

After a valid offer the layered client saves the origin, including its scheme and port, in
`user://session-hosts.json`. HTTP and HTTPS on the same host and port have separate entries.
Advertisements never change saved names, identifiers or order. The layered client leaves the legacy
`user://hosts.json` file untouched.

Each file contains a JSON array of up to 20 entries ordered from most to least recently used.
The `last_used_unix` field is Unix time in whole seconds. Array order also preserves usage order
when entries were used in the same second.

```json
[
  {"origin":"http://192.168.1.5:13338","name":"Living room","last_used_unix":1780675200,
   "id":"0123456789abcdef0123456789abcdef"}
]
```

`id` is optional: the [host's identifier](#host-identifier) where one was heard by the time of the
offer, by announcement or reply, at that origin or with the choice. An offer for which none was
heard leaves the entry's `id` as it was. A file without identifiers loads unchanged, an `id` of
another form is dropped from its entry, and a client that does not know the field reads the list
and leaves the field out when it next writes it.

Legacy manual entry accepts a host of up to 253 characters and an optional port of up to five
digits, defaulting to 13337. Legacy origins have the form `http://<host>:<port>` with one host
and a port from 1 through 65535. Host names can
contain letters, numbers, combining marks, periods, underscores and hyphens. IPv6 addresses use brackets.
Other schemes, paths, user info, queries and fragments are rejected. A single trailing slash is removed
from saved origins. Remembering an origin moves it to the front and evicts the last entry if the list is full.

A corrupt or unreadable file is logged and loaded as an empty list. The next successful change writes
the full list to a temporary file, verifies the bytes after closing it and renames it into place.
Control characters in names are preserved with JSON escapes. On Windows the previous file is kept
at a recovery path during replacement so the client can load it if interrupted.
