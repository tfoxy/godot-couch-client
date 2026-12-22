# Host discovery and saved hosts

The native shell discovers hosts while the hosts screen is visible. Select a nearby or saved
host, or use **Enter address**. Use **Forget** to remove a saved entry.

## Layered sessions

Discovery suggests HTTP addresses. The layered client only shows suggestions that meet the
[session transport rules](session.md#transport-and-host-identity). It accepts canonical IPv4
addresses in `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` and `169.254.0.0/16`, plus
`127.0.0.1`. Type `192.168.1.5:13337` or just `192.168.1.5` for the default port.
An explicit `http://` defaults to port 80. All other addresses need `https://`, which defaults
to port 443. Put brackets around an IPv6 address.

The client waits for the player to select a host before requesting its offer. HTTP rows are
marked **Unencrypted local connection**. The player must press **Join** even for live view
alone. Extra controls are available over HTTP, and prediction requires HTTPS. A failed HTTPS
connection never switches to HTTP.

## Discovery protocol v1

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

Integers use digits without a decimal point or exponent and may have at most 32 digits.
The client accepts replies up to 16,384 bytes with at most 16 levels of JSON objects or arrays.
A JSON escape for NUL (backslash followed by `u0000`) makes a reply invalid.
A literal backslash followed by the text `u0000` is allowed. The client ignores and counts invalid replies.
The client connects using the advertised host and port. The URL and name are advisory.

Discovery reports hosts by their HTTP origin, including an explicit port and brackets around an
IPv6 address, for example `http://[2001:db8::10]:13338`. An advertised host must form a valid legacy
HTTP origin. The layered hosts screen applies the additional IPv4 rule above.
Discovery emits `host_found` once per origin, and each valid
repeat refreshes that origin's last-seen time. After 10 seconds without a reply for an origin,
discovery emits `host_lost`.

## Saved hosts

After a valid offer the layered client saves the origin, including its scheme and port, in
`user://session-hosts.json`. HTTP and HTTPS on the same host and port have separate entries.
Advertisements never change saved names or order. The layered client leaves the legacy
`user://hosts.json` file untouched.

Each file contains a JSON array of up to 20 entries ordered from most to least recently used.
The `last_used_unix` field is Unix time in whole seconds. Array order also preserves usage order
when entries were used in the same second.

```json
[
  {"origin":"http://192.168.1.5:13338","name":"Living room","last_used_unix":1780675200}
]
```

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
