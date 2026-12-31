# Host library

The host library is the part of a couch co-op mod that runs on the PC and is the same for every
game. It is one native file with two entries: a C interface, which a C# mod loads, and a
GDExtension class, `CouchHost`, for GDScript. Both reach the same host, one per process. It lives
in [`host/`](../host).

This page is the contract between the library and its callers. The interface has ABI version 1.
Readers ignore JSON members they do not know.

The [shared host dialog](host-dialog.md) is a script-only UI for consuming mods. It takes the
mod’s values and emits commands for it to handle. Build its separate resource pack with
`python3 host/scripts/build-ui.py --out couch_host_ui.pck`; it works in Godot 4.1.1 through 4.7.2.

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
frees it, and nothing of it runs afterwards, with [one exception](#a-change-that-outlives-the-host):
a firewall change that still runs.

Without `start` there is no thread, socket or timer. A started host has one sleeping thread and no
socket until it is asked to [announce](#announcing), and a
[firewall request](#firewall-requests) has a thread of its own while it runs. `stop` ends the
announcing, and every socket is closed when it returns.

### Changes

`poll` gives `{"changed":["trouble"]}`: the names of the parts of the host's [state](#state),
`trouble`, `announcing` or `firewall`, that changed since this holder's last poll, each once
however often it changed. With nothing changed it gives a null pointer and length 0. Every holder
has its own list.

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
| `{"firewall":"read"}`, `{"firewall":"fix"}` | `{}` at once; see [Firewall requests](#firewall-requests) |
| `{"state":{}}` | [What the host knows now](#state) |
| `{"qr":"text"}` | `{"size":n,"rows":[…]}`: the modules of a QR code with medium error correction, one string of `0` and `1` (dark) per row |

`addresses`, `rank`, `join_link`, `discovery` and `qr` need no `start` and start nothing. Nor do
`connected`, `state` and `{"announce":false}`. `{"announce":true}` and both `firewall` requests
need `start`, and get status 4 without it.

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

The firewall request uses this same order when choosing the players' network. The IPv4 address
in `configure.host` wins if it is still in the offered list when the request starts. Otherwise the
first offered address is used. The library keeps the Windows interface index of that adapter
internally for the whole request.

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
{"configure":{"name":"Living room","title":"A Game","host":"192.168.1.5","url":"http://192.168.1.5:13337/","port":13337,
  "udp_ports":[13338,13339],"executable":"/abs/path","settings_dir":"/abs/dir","firewall":true}}
```

| Member | Value |
| --- | --- |
| `name` | The host's name, a string. NUL is left out of it, and it is cut after 512 characters |
| `title` | The game's title, a string, for the [firewall rules](#change). It is cut as `name` is. It may be missing, null or blank, and then `name` stands in for it. Any other type is refused with status 4, and the earlier configuration stays |
| `host`, `url` | What a discovery reply says. `host` is a non-empty string of at most 253 characters; `url` is at most 512 characters, and may be missing or null. Neither may hold NUL |
| `port` | The game's port, an integer from 1 to 65535 |
| `udp_ports` | Optional array of up to 128 integers from 1 to 65535. Linux also needs UDP on these ports. Missing means none. Windows rules apply to the program and ignore the list |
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
{"id":"0123456789abcdef0123456789abcdef","announcing":false,
  "trouble":[{"address":"192.168.1.9","code":"timeout","age_s":4}],
  "firewall":{"verdict":"unknown","system":"","command":"","busy":"","result":"",
    "blocking":[],"allowed":[],"networks":[]}}
```

| Member | Value |
| --- | --- |
| `id` | The [host identifier](discovery.md#host-identifier), or `""` before `configure` |
| `announcing` | Whether `announce` is on |
| `trouble` | The rows, in the order they appeared. `age_s` is in whole seconds |
| `firewall` | The last [reading](#reading) and the status of [firewall requests](#firewall-requests) |

Every `firewall` object has all eight members. Read an unfamiliar verdict as `unknown`.

| Member | Value |
| --- | --- |
| `verdict` | The verdict of the last reading, or `unknown` before one |
| `system` | `windows`, `ufw`, `firewalld` or `""` if none identified |
| `command` | On Linux, a [terminal alternative](#terminal-alternative) for the player, or `""` when unavailable |
| `busy` | `read` or `fix` while a request runs, otherwise `""` |
| `result` | The result of the last [change](#change), or `""` before one or when a request starts |
| `blocking` | Display names of the Block rules behind the verdict |
| `allowed` | Network profiles where Allow rules cover both TCP and UDP |
| `networks` | The profile of the players' network, if known |

The three lists are empty outside Windows. They come from the same reading as `verdict`. All three are empty before the first
reading and whenever the verdict is `unknown`. A change to any list counts as a change to
`firewall` for [`poll` and `wait`](#changes), even if the verdict stays the same.

## Firewall

The library checks the players' network on Windows and Linux. Only an explicit `fix` can ask
the system to let players in. Nothing is asked before the first `configure` or with
`"firewall":false`. On other systems the verdict stays `unknown`.

### Reading

#### Linux

The game needs TCP and UDP on `port` and UDP on every additional `udp_ports` entry.
A running firewalld takes precedence. The library asks for the zone of the interface
chosen in [Addresses](#addresses). Panic mode or lockdown gives `managed`. A zone with
target ACCEPT or with open ports or matching private-network rich rules covering the whole
set gives `allowed`. A missing port gives `not_allowed`. An unreadable zone gives `unknown`.

Otherwise, enabled ufw with a closed input policy gives `suspected`. Reading the rules
requires a password. Only the elevated reading of `ufw status verbose` after a change
can confirm `allowed`. Later readings in the same process keep that confirmation for
the same ports while the ufw configuration stays unchanged.

With neither firewall in use as above, `system` is empty and the verdict is `unknown`.
The library does not inspect custom nftables or iptables rules.

#### Windows

A rule counts only when it is inbound and enabled, names that full path (environment variables
expanded, case ignored), covers the profile in question and covers the game's traffic: protocol
TCP, UDP or any; local port any, or a list or range with the game's port; remote address any or
the local subnet; and no further condition, such as an interface, a service or a user. A rule for
the same file name in another folder never counts.

The library reads the connection profile of the adapter chosen as described in [Addresses](#addresses).
An active profile is the profile of that network with its firewall on. Windows rules apply by
profile (Domain, Private or Public), so other adapters of the same profile share the verdict and
rules. Adapters of other profiles have no bearing on the verdict. A profile whose firewall is off
keeps nothing out, so it never counts against the game. Without an offered address, a readable
adapter list or a connection profile for the selected adapter, the verdict is `unknown`.
The first verdict that applies wins:

| Verdict | When |
| --- | --- |
| `unknown` | Something that is needed could not be read, there is no active network, or no rule can name the program |
| `managed` | On an active profile, policy ignores local rules, all incoming connections are blocked, or a policy rule that counts blocks the game |
| `blocked` | On an active profile, a Block rule counts, for TCP or UDP |
| `not_allowed` | On an active profile, TCP or UDP has no Allow rule that counts |
| `allowed` | Otherwise, which includes a firewall that is off on the players' network |

`blocking` lists the rules that count on an active profile and caused `blocked`. For `managed`
it lists only the policy Block rules that count on an active profile. Otherwise it is empty.
The ordinary query reads the display names. The elevated change still uses internal rule names.
A missing or empty display name is skipped and has no effect on the verdict. The list keeps the
first four names in reading order, replaces each control character with a space and cuts each
name after 128 characters.

`allowed` lists each profile at most once, in the order `domain`, `private`, `public`. It includes
every profile where rules that count allow both protocols, even if the PC is elsewhere or a Block
rule takes precedence. `networks` holds the profile of the players' network, including when its
firewall is off, or is empty when the verdict is `unknown`.

The library adds no network name, program path or account name to these lists. A display name
is text someone chose and can contain anything, including a personal path. A mod must check
each name before showing it or including it in a report.

No rule can name a path with `%`, since Windows expands variables in a rule's program and a rule
would then be for another one, or with a character that no Windows path has: `"`, `<`, `>`, `|`,
`*`, a control character, or `?` outside the prefix `\\?\`. For such a path there is no reading and
no prompt.

### Change

#### Linux

A mod must ask for a change only when the player presses the button. Some systems,
including Arch, can count cancelling the prompt as a failed login and lock the
account for 10 minutes after three failures.

One system password prompt lets the game open just its ports to IPv4 sources in
`10.0.0.0/8`, `172.16.0.0/12` and `192.168.0.0/16`. These rules apply to any program
listening on those ports. The library never enables, disables, reloads or resets the
firewall. It only adds missing rules. Two games can share a rule, and changing a
game's port leaves its old rules in place. Before removing a rule by hand, check
whether another game or program still needs it.

- The library checks `ufw status verbose` before adding anything. An incoming DENY,
  REJECT or LIMIT covering a needed port and overlapping a private range stops the
  whole change, even on a single interface. The verdict is `not_allowed` and the
  result is `not_fixed`. Otherwise ufw gets TCP and UDP allows per range with the
  comment `Couch host`. Each UDP rule lists at most 15 ports. To remove one,
  run `sudo ufw status numbered` and then `sudo ufw delete NUMBER`. Check the
  numbers again after each deletion.
- firewalld gets rich rules in the chosen zone, both permanent and runtime. List them
  with `sudo firewall-cmd --zone=ZONE --list-rich-rules`. Look for
  `rule family="ipv4" source address="SOURCE" port port="PORT" protocol="PROTOCOL" accept`.
  Use `sudo firewall-cmd --zone=ZONE --remove-rich-rule='RULE'` with the exact rule
  text. Repeat both commands with `--permanent` for the saved configuration.

An interrupted change can be retried. The library reads the rules again to check
all required ports, protocols and ranges. A confirmed change gives `done`.
A refusal gives `refused` and keeps the previous reading. If the system cannot show
the prompt, including when pkexec or an authentication agent is unavailable, access is
denied or Steam cannot launch on the host, the result is `no_prompt`. A mod can show
`command` for the player to run in a host terminal. An unreadable result gives `unknown`.

##### Terminal alternative

The player can type `command` in a host terminal. It uses the firewall's own tool and
`sudo`. Its scope differs from the automatic change.

- For ufw the command opens TCP and UDP only to the private range containing the
  players' address, for example `sudo ufw allow from 10.0.0.0/8 to any port 13337`.
  Additional UDP ports follow in groups of up to 15, with consecutive numbers
  written as ranges. Without a known private range the command is empty. The
  command does not check for conflicts first. Review `sudo ufw status verbose`
  before running it. An unelevated reading still gives `suspected`.
- For firewalld the command uses `--add-port` in the selected zone at runtime and
  again with `--permanent`. **This opens the ports to all sources in that zone**,
  including non-local addresses. Without a known zone the command is empty. A new
  reading can confirm `allowed`. To undo, check `sudo firewall-cmd --zone=ZONE --list-ports`
  and use `--remove-port=PORT/PROTOCOL` for each entry. Check both runtime and permanent
  settings.

#### Windows

One change asks with one Windows prompt, which names Windows PowerShell. The elevated part does
only this, in this order:

1. It creates or replaces two rules, `CouchHost-Inbound-TCP-<id>` and
   `CouchHost-Inbound-UDP-<id>`, shown as `<title> co-op (TCP)` and `(UDP)`. `<id>` is the first
   16 hex digits of the SHA-256 of the lower-case full path in UTF-8, so each installation has its
   own pair. Each allows its protocol inbound for that program, on any local port, from the local
   subnet, on the active profile of the players' network and on those that the pair already
   covered. A different profile on a VPN or virtual machine network adds no profile to the pair.
   The rules apply to every adapter of each covered profile.
2. It disables the Block rules of this PC that count on the active profile of the players' network.
   It deletes none of them. A rule that also covers other profiles is disabled as a whole; Windows still refuses
   incoming connections there by default. A Block rule for single addresses or for another port
   is somebody's own choice and stays.

The new pair is made first: a Block wins over every Allow, so the pair lets nothing in while the
Block stands, and a change that is cut short leaves the game blocked, not without its rules.

When a rule under one of those two names belongs to another program or is not an Allow, or when
a fact that the reading needs is missing or unheard of, including the selected adapter's connection
profile, nothing at all is changed.

The result of a change comes from a new reading afterwards, never from how the elevated process
ended. The closing reading uses the same interface index as the elevated change:

| Result | When |
| --- | --- |
| `done` | The reading says `allowed` |
| `refused` | The player refused the prompt. There is no reading |
| `not_fixed` | The reading still says `blocked` or `not_allowed`, as after half a change |
| `managed` | The reading says `managed` |
| `unknown` | The reading says `unknown`, or [no prompt was shown](#when-no-prompt-is-shown) |

### How it runs

On Linux, commands run by full path with a clean environment. In Steam's pressure vessel
the library reads the host's configuration under `/run/host/etc` and uses
`steam-runtime-launch-client` with `SRT_LAUNCHER_SERVICE_ALONGSIDE_STEAM` for host commands.
Only a change uses `pkexec --disable-internal-agent /bin/sh -s -- allow-local-players`
followed by `ufw` or `firewalld ZONE` and the port numbers. The library checks the
zone name and ports. It sends the constant script on standard input, including
through Steam. The shell must read the entire script before it runs anything.
The script runs the system Python 3 in isolated mode with a fresh environment.
The prompt has no time limit. Readings have 30 seconds and the change has 45 seconds
after the answer.

#### Windows

Both the reading and the change are the system's own Windows PowerShell, by its full path under
the system folder, with `-NoProfile -NonInteractive`. The script is a constant that first limits
`PSModulePath` to the system's module folder and `PATH` to PowerShell's own folder, since
PowerShell would run a program in `PATH` that is named like a cmdlet instead of loading the
cmdlet's module. It is the text of `-Command`, so no script file is written. The program's path
and the title go into it as Base64 of UTF-16, each in one single-quoted literal, and the port and
interface index as numbers: no text becomes part of the script. The title in the rules is cut to
64 characters, without control characters and `|`.

The elevated start names the machine's own class of programs,
`HKEY_LOCAL_MACHINE\Software\Classes\exefile`, for what `runas` starts, so that an entry in the
user's own classes cannot put another command in PowerShell's place.

A reading runs without elevation and is ended after 30 seconds. After the answer to the prompt the
library waits at most 45 seconds for the change, and goes on as soon as it ends. It cannot end an
elevated process, so after 45 seconds it reads whatever the firewall says.

### When no prompt is shown

On Windows the result is then `unknown`:

- no offered address or interface index could be found, including when the adapters cannot be read;
- no rule can name the program, as in [Reading](#reading);
- the user's `Environment` or `Volatile Environment` key in the registry has a value whose name
  starts with `COR_`, `COMPLUS_` or `APPDOMAIN_MANAGER_`, or is `windir` or `SystemRoot`, or those
  keys cannot be read. This also stops a PC where the user has set such a variable for their own
  work;
- the user's `HKEY_CURRENT_USER\Software\Microsoft\.NETFramework` key has a value whose name
  starts with `COR_`, or is `Version` or `InstallRoot`, or the key is there but cannot be read;
- the machine's class of programs cannot be opened.

The checks of the user's registry are a partial defence. Windows PowerShell is a .NET program, and .NET loads a
library that such a variable, or such a value of that key, names before the first line of any
script, in the elevated process too, which gets the user's variables and key from the registry.
`windir` and `SystemRoot` say where system libraries are looked for. Every elevated PowerShell on
Windows has this weakness. The check stops what was left there, not a program that sets it while
the prompt is open.
When the player accepts with another account's password, that account's variables and key count,
which the library does not read.

### Firewall requests

`{"firewall":"read"}` takes a reading, and `{"firewall":"fix"}` asks for the change. Both return
`{}` at once, and the work runs on its own thread, which ends when it is done. The prompt and the
waits are never on the caller's thread. The host marks `firewall` as changed when the work starts
and when it ends.

One runs at a time: a request while `busy` is not `""` does nothing. Nor does `fix` while the
elevated process of an earlier change still runs after its wait, as far as that process's handle
tells: two changes at once could each remove a rule that the other has just made. A request that
starts work empties `result`. A refused prompt keeps the previous verdict and its lists.
Every request selects the players' network on its own thread when it starts. Every reading queries
the firewall again.

The reading and the result apply to one program, port and configured host. A `configure` that
changes `executable`, `port`, `udp_ports` or `host`, or turns `firewall` off, clears the verdict, its lists and
the result. Work already running cannot set them again. The library awaits another request from
the mod.

`stop` waits for neither: a reading or a change that runs still finishes and shows in the state.
The last release ends the process of a running reading and joins its thread. When a process that
the game started just then holds the reading's output open, the thread that reads it is left after
one second, and the library pins its file as for a change.

#### A change that outlives the host

A running change is the one exception to "nothing runs after the last release". It may wait for
the system prompt, which nothing can end. `release` and `stop` do not wait for it, and before
its thread starts the library pins its own file in memory, so that unloading the library is safe.
When it cannot, it shows no prompt, and the result is `unknown`.

The thread ends by itself, at most 75 seconds after the prompt is answered: up to 45 seconds for
the change, then up to 30 seconds for the reading, whose process it ends at that point. A reading
cut off this way gives `unknown`. The result belongs to the host that asked, and a host acquired
later never sees it. Until the thread has ended, that later host's `busy` is `fix`, and its
firewall requests do nothing.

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

The macOS firewall asks per program and can let signed apps in automatically. The library
does nothing to it. The macOS code has not run on a Mac. The tests run its reading of the routing table, the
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

The firewall's tests read recorded facts, change a fake store of rules and hold a stand-in's
prompt open; no test runs PowerShell. One unloads the library of the `firewall-standin` example
while its change runs, on Linux. Linux tests run the embedded script against stand-in commands
in a private directory. The `firewall-check` example, which is not shipped, works on Windows
and Linux. Only `self-test` requires Windows.

| Command | Does |
| --- | --- |
| `firewall-check self-test` | Runs the script's own choice of rules in Windows PowerShell on the recorded facts, and changes nothing |
| `firewall-check read --program PATH --port N [--address IPv4]` | Prints the verdict for that program and port |
| `firewall-check state --program PATH --port N [--address IPv4]` | Requests one reading, waits for it to finish and prints the `firewall` object of [state](#state) as one line of JSON |
| `firewall-check fix --program PATH --port N [--address IPv4]` | Shows the system prompt, changes the firewall and prints the result |
| `firewall-check serve --port N` | Is a game to ask about: it listens on TCP and UDP `N`, announces itself, and prints its own path, the owner of each socket, each connection and datagram, and each trouble message |

`read`, `state` and `fix` use the address selection of [Addresses](#addresses), with `--address`
as the configured host if supplied. They print the selected address and interface index to stderr.

`host/scripts/test-linux-firewall.sh` checks TCP and UDP from a peer container on an
internal Docker bridge. Supply locally installed images as `ARCH_UFW_IMAGE` and
`FEDORA_FIREWALLD_IMAGE`, each in `name@sha256:…` form. Both need iproute2, Python 3
and coreutils. Arch needs ufw and its packet filter tools. Fedora needs firewalld,
a system D-Bus daemon and `gdbus`. The containers get `NET_ADMIN` in their own network
namespaces. The test runs the change twice as root inside each server, without a
prompt. It then runs the terminal alternative without `sudo` in a fresh server.
For each case it checks both protocols from all three private ranges and one
outside address before enabling the firewall, before the change and after it.

`cargo run --manifest-path host/Cargo.toml -p couch-host-core --example addresses` prints this
PC's addresses, one line each in the form of a mod's start log. With
`--target x86_64-pc-windows-gnullvm` and that toolchain's linker, `cargo build` makes the same
program for Windows.
