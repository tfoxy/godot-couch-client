# Host library

The host library is the part of a couch co-op mod that runs on the PC and is the same for every
game. It is one native file with two entries: a C interface, which a C# mod loads, and a
GDExtension class, `CouchHost`, for GDScript. Both reach the same host, one per process. It lives
in [`host/`](../host).

This page is the contract between the library and its callers. The interface has ABI version 1.

## Files

`host/scripts/build.sh --target linux|windows|macos --out DIR` puts one stripped library,
`couch_host.gdextension` and the `THIRD_PARTY_LICENSES.txt` to ship with them into `DIR`:

| Target | Library | Needs |
| --- | --- | --- |
| `linux` | `libcouch_host.so`, x86_64, glibc 2.34 or later | Linux |
| `windows` | `couch_host.dll`, x64 | The llvm-mingw toolchain pinned by Scenewire |
| `macos` | `libcouch_host.dylib`, universal | A Mac |

The extension loads in Godot 4.1 and later 4.x. A mod loads the file by absolute path, and a C# mod
loads the same file as its GDExtension does, so that both see the same host.

## C interface

Every function except `couch_host_abi_version`, `couch_host_reason` and `couch_host_free` returns
a status, and none of them unwinds into the caller.

| Function | Does |
| --- | --- |
| `uint32_t couch_host_abi_version(void)` | Gives the library's ABI version |
| `const char *couch_host_reason(int32_t status)` | Gives an English reason for a status. The text is NUL-terminated and is not freed |
| `int32_t couch_host_acquire(uint32_t abi_version, uint64_t *handle)` | Gives a new handle to the process's one host |
| `int32_t couch_host_start(uint64_t handle)` | Starts the host |
| `int32_t couch_host_stop(uint64_t handle)` | Stops the host, for every holder. Stopping a stopped host is `ok` |
| `int32_t couch_host_release(uint64_t handle)` | Ends this handle only. The last release stops the host |
| `int32_t couch_host_call(uint64_t handle, const uint8_t *request, size_t length, uint8_t **response, size_t *response_length)` | Answers one [request](#requests) |
| `int32_t couch_host_poll(uint64_t handle, uint8_t **text, size_t *length)` | Gives this holder what [changed](#changes) since its last poll |
| `int32_t couch_host_wait(uint64_t handle, uint32_t timeout_ms)` | Blocks until something [changed](#changes) |
| `void couch_host_free(uint8_t *text, size_t length)` | Returns a text of `call` or `poll` |

Requests and answers are UTF-8 JSON of at most 65,536 bytes, without a terminator. A caller frees
each text it is given with `couch_host_free`, with the length it came with.

| Status | Value | Reason |
| --- | --- | --- |
| ok | 0 | |
| null | 1 | A required pointer is null |
| too long | 2 | A request, an answer or the text of a code is too long |
| UTF-8 | 3 | The request is not valid UTF-8 |
| request | 4 | Not a request this library knows, or `announce` turned on before `start` |
| ABI | 5 | The caller was built for another ABI version, and gets no handle |
| handle | 6 | The handle is released or unknown |
| started | 7 | The host is already started |
| I/O | 8 | The host could not open its socket or thread |
| internal | 9 | An error inside the library |

### Handles

Every `acquire` gives a new handle to the one shared host, so that each part of a process that
uses it holds its own. `release` ends only that handle, and a released or unknown handle gets
status 6 from every function. Handles are not used twice. The last release stops the host and
frees it, and nothing of it runs afterwards.

Without `start` there is no thread, socket or timer. A started host has one sleeping thread and no
socket until it is asked to [announce](#announcing). `stop` ends the announcing, and every socket
is closed when it returns.

### Changes

`poll` gives `{"changed":["trouble"]}`: the names of the parts of the host's [state](#state),
`trouble` or `announcing`, that changed
since this holder's last poll, each once however often it changed. With nothing changed it gives a
null pointer and length 0. Every holder has its own list.

`wait` blocks until something changed for this holder, the time is over, or the host was stopped,
all of which give `ok`, or until the handle is released, which gives status 6. A change or a stop
from before the call ends it at once, so none is missed between two waits. It holds no lock that
another call needs. A caller that waits on a thread of its own releases the handle to end the
wait, and joins the thread before it unloads the library.

## Requests

A request is an object with one member, whose name says what is asked.

| Request | Answer |
| --- | --- |
| `{"addresses":{}}` | [This PC's addresses](#addresses), best first |
| `{"rank":{"adapters":[…]}}` | The same list from adapters given as facts, for tests and comparison |
| `{"join_link":{"address":"192.168.1.5","port":13337}}` | `{"link":"http://192.168.1.5:13337/#a=10.0.0.3"}`: the [join link](#join-link) |
| `{"configure":{…}}` | `{}` |
| `{"discovery":{"datagram":"…"}}` | `{"reply":"…"}` or `{"reply":null}`: the [discovery reply](#discovery-reply) |
| `{"announce":true}` | `{}`; players can or cannot join now: see [Announcing](#announcing) |
| `{"connected":{"address":"192.168.1.9"}}` | `{}`; a device's connection was accepted: see [Trouble](#trouble) |
| `{"state":{}}` | [What the host knows now](#state) |
| `{"qr":"text"}` | `{"size":n,"rows":[…]}`: the modules of a QR code with medium error correction, one string of `0` and `1` (dark) per row |

`addresses`, `rank`, `join_link`, `discovery` and `qr` need no `start` and start nothing. Nor do
`connected`, `state` and `{"announce":false}`. `{"announce":true}` needs `start`, and gets status 4
without it.

### Addresses

`addresses` reads the adapters when it is asked, and answers with one entry per IPv4 address that a
player's device could use, best first:

```json
{"addresses":[{"address":"192.168.1.5","adapter":"Ethernet","kind":"ethernet","virtual":"",
  "gateway":true,"private":true,"type":"Ethernet","origin":"Dhcp","score":55}]}
```

| Member | Value |
| --- | --- |
| `address` | The IPv4 address |
| `adapter` | The adapter's name |
| `kind` | `ethernet`, `wifi` or `other`. A virtual adapter is `other` |
| `virtual` | `""` for a physical adapter, `os` when the system says it is virtual, `name` when its description names it |
| `gateway` | The adapter has an IPv4 gateway |
| `private` | The address is in 10/8, 172.16/12 or 192.168/16 |
| `type`, `origin` | The names that .NET's `NetworkInterfaceType` and `PrefixOrigin` give. A value without a name is its number |
| `score` | The rank, higher first |

When the system cannot list its adapters, the list is empty and `error` says why.

Adapters that are down or loopback, and the addresses 127/8 and 0.0.0.0, are left out. The score
adds 32 for a gateway, 16 for wired or 8 for Wi-Fi, 4 for an address outside 100.64/10, 169.254/16
and 172.17/16, 2 for a private one and 1 for one from DHCP. Equal scores keep the order in which
the system lists the adapters.

An adapter is virtual when the system says so (Windows: no hardware interface, no connector or no
physical medium; Linux: no device behind the interface), or else when its description has the word
`virtual`, `vpn`, `tunnel`, `loopback` or `tap`, or the text `host-only`. Linux and macOS have no
description, so the name is read. Outside Windows the origin is `Other`. Linux gives a Wi-Fi card
the type `Ethernet`, as .NET does there.

`rank` takes `adapters`, a list in the order a system would give, each with all of `name`, `type`,
`up`, `loopback`, `address` (IPv4 or IPv6), `origin`, `gateway` and `virtual`.
[`vectors/net/adapters.json`](vectors/net/adapters.json) holds its cases.

### Join link

`join_link` gives the link to the game at `address` and `port`. After `#a=` it lists up to three of
this PC's other addresses, best first, for a device that cannot reach the one in front. They are
private addresses (10/8, 172.16/12 or 192.168/16) of adapters that are not virtual, without the
one in front. With none there is no list. `address` is the mod's choice and can be any IP address
or host name; an IPv6 address gets its brackets, and a text that would change the shape of the link
is not a request. [Session v1](session.md#pasted-join-links) describes how the client reads it.

### `configure`

The mod says what it knows about its game. A later `configure` replaces all of it. It is allowed
before and after `start`.

```json
{"configure":{"name":"Living room","host":"192.168.1.5","url":"http://192.168.1.5:13337/","port":13337,
  "executable":"/abs/path","settings_dir":"/abs/dir","firewall":true}}
```

| Member | Value |
| --- | --- |
| `name` | The host's name, a string. NUL is left out of it, and it is cut after 512 characters |
| `host`, `url` | What a discovery reply says. `host` is a non-empty string of at most 253 characters; `url` is at most 512 characters, and may be missing or null. Neither may hold NUL |
| `port` | The game's port, an integer from 1 to 65535 |
| `executable` | The absolute path of the game's program |
| `settings_dir` | The absolute path of the folder for the library's own settings |
| `firewall` | A boolean |

### Discovery reply

The mod owns its discovery socket. It hands each datagram it receives to `discovery` as text, and
sends the `reply` back to the datagram's source. The reply is null when the datagram is not the
probe of [discovery v1](discovery.md#discovery-protocol-v1), or before `configure`.

The reply holds `host`, `port`, `url` and `name` as `configure` kept them, followed by the
[host identifier](discovery.md#host-identifier). Characters are Unicode scalar values, and with
those limits a reply stays within the 16,384 bytes that a client accepts. Up to the identifier, its bytes are those that
.NET's `Utf8JsonWriter` writes.

The identifier is kept in `couch-host.json` in `settings_dir`, which the library makes when it is
missing. The file is written whole under another name before it is put in place. Of two hosts
that first use one folder at the same moment, the first to put its file there gives both their
identifier; on a file system without hard links, the last one may win instead. An unreadable or
malformed file is replaced. When the folder cannot be written, the identifier lasts until the process ends.

### Announcing

After `{"announce":true}` the host sends the [announcement of discovery
v1](discovery.md#announcements) every 2 s, until `{"announce":false}` or `stop`. It sends from one
socket per LAN adapter, to UDP port 13336 at `255.255.255.255` and at the adapter's directed
broadcast address. Each socket is bound to its adapter's address and a port that the system
picks, so another program on the PC, such as a second game or the client, may hold port 13336.
The announcement's `host` is
the address it is sent from, because a client counts no other; `port`, `name` and the identifier
are those of `configure`. Before `configure` there is nothing to say and no socket.

A LAN adapter is one that is up, is not virtual, is wired or Wi-Fi, and has a private address
(10/8, 172.16/12 or 192.168/16) with a subnet of at most 30 bits. An adapter with several such
addresses uses the best ranked one. The adapters are read again every 10 s and after a send that
failed. An adapter whose socket cannot be opened is left out until the next reading, and the
others go on.

### Trouble

A client that could not connect sends a [trouble message](discovery.md#trouble-messages) back to
the socket that announced to it. It counts only when its `id` and `port` are those announced and
its source is a private address in that adapter's subnet, and at most once per source and second.
For 10 s after `connected` named an address, messages from it do not count, so that a late repeat
does not bring its row back. The host answers nothing to a trouble message.

Each source that counts has one row, with the code of its last message and the time since it.
There are at most 8 rows: while there are 8, another source gets none. A row goes 2 minutes after
its last message, or as soon as its address connects. The mod calls `connected` with the address
of every TCP connection it accepts while announcing; an IPv4 address mapped into IPv6 is the IPv4
one, and a zone after `%` is ignored. Ending the announcing keeps the rows, and the last release
forgets them.

### State

```json
{"id":"0123456789abcdef0123456789abcdef","announcing":true,
  "trouble":[{"address":"192.168.1.9","code":"timeout","age_s":4}],
  "firewall":{"verdict":"unknown","busy":"","result":""}}
```

| Member | Value |
| --- | --- |
| `id` | The [host identifier](discovery.md#host-identifier), or `""` before `configure` |
| `announcing` | Whether `announce` is on |
| `trouble` | The rows, in the order they appeared. `age_s` is in whole seconds |
| `firewall` | The library does not read the firewall yet: the verdict is `unknown`, and the other two are empty |

## GDScript

`CouchHost` is a `RefCounted`. Each object holds a handle of its own from its creation until it is
freed, so freeing the last one stops the host.

| Method | Gives |
| --- | --- |
| `start() -> int`, `stop() -> int` | A status |
| `call_json(request: String) -> String` | The answer, or `{"error":reason,"status":n}` |
| `poll() -> String` | What changed, or `""` |
| `wait(timeout_ms: int) -> int` | A status. It blocks, so it is for a `Thread`; wait for that thread before the library is unloaded |

## C#

[`host/csharp/CouchHostNative.cs`](../host/csharp/CouchHostNative.cs) declares the C interface for
a mod to compile in, with no Godot type. `CouchHostNative.Load(path)` loads the library, and
`TryAcquire` gives a `CouchHostSession`, whose `Dispose` releases its handle.

## macOS

The macOS code has not run on a Mac. The tests run its reading of the routing table, the
interface types and the Wi-Fi media word on made-up values under Linux, and type-check it for both
Apple targets. Untested are the library's build and load there, the listing of the adapters, and
the announcing. In particular, macOS may send a datagram for `255.255.255.255` through its
primary interface whatever address the socket is bound to; a client on another adapter's network
would then hear only the directed broadcast.

## Tests

`scripts/heavy.sh host -- bash host/scripts/test.sh` runs every host test. It needs the engines
4.1.1, 4.5.1 and 4.7.2 as `<version>/godot` under `.local/engines` or `HOST_ENGINES_DIR`;
`HOST_ENGINES=skip` leaves them out and says so in its last line. It type-checks the macOS code for
each of `aarch64-apple-darwin` and `x86_64-apple-darwin` whose Rust target is installed, and names a
missing one in its last line.

`cargo run --manifest-path host/Cargo.toml -p couch-host-core --example addresses` prints this
PC's addresses, one line each in the form of a mod's start log. With
`--target x86_64-pc-windows-gnullvm` and that toolchain's linker, `cargo build` makes the same
program for Windows.
