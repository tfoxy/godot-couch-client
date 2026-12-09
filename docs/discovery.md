# Host discovery and saved hosts

The shell discovers hosts while the hosts screen is visible. Successful sessions add hosts
to the Saved list. Use Forget to remove an entry or Enter address to connect by host name
or IP address. Typed hosts are limited to 253 characters, and ports to five digits.
The default port is 13337. Put brackets around a typed IPv6 address.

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
{"t":"couchcoop-host","v":1,"host":"192.0.2.10","port":13338,"url":null,"name":"Living room"}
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
IPv6 address, for example `http://[2001:db8::10]:13338`. An advertised host must form a valid origin
under the same rule as a saved host. Discovery emits `host_found` once per origin, and each valid
repeat refreshes that origin's last-seen time. After 10 seconds without a reply for an origin,
discovery emits `host_lost`.

## Saved hosts

`user://hosts.json` contains a JSON array of up to 20 entries ordered from most to least recently
used. The `last_used_unix` field is Unix time in whole seconds. Array order also preserves usage order
when entries were used in the same second.

```json
[
  {"origin":"http://192.0.2.10:13338","name":"Living room","last_used_unix":1780675200}
]
```

Origins have the form `http://<host>:<port>` with one host and a port from 1 through 65535. Host names can
contain letters, numbers, combining marks, periods, underscores and hyphens. IPv6 addresses use brackets.
Other schemes, paths, user info, queries and fragments are rejected. A single trailing slash is removed
from saved origins. Remembering an origin moves it to the front and evicts the last entry if the list is full.

A corrupt or unreadable file is logged and loaded as an empty list. The next successful change writes
the full list to a temporary file, verifies the bytes after closing it and renames it into place.
Control characters in names are preserved with JSON escapes. On Windows the previous file is kept
at a recovery path during replacement so the client can load it if interrupted.
