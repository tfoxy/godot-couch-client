# Couch Client core contract

The core is a pure Rust library shared by both shells. It has no dependencies
on files, the network, clocks, rendering or platform lifecycle. The shells
own storage, admission, transport, subscriptions and persistence.

## JSON interface

The stateless entry point is `couch_client_core::call(method, input)`. Create
one `couch_client_core::Session::new()` per session and use its
`call(method, input)` for stateful calls. Method names and inputs are UTF-8
strings, and each input and response is a JSON document. The handle starts
empty. Dropping it releases its state and any metrics run.

Every call returns an object with `ok` or an `error` code. Validation
verdicts and host confirmation use `ok: false` as documented below.
Malformed JSON or invalid arguments return errors and leave state intact.
The following codes apply across the interface.

| Code | Meaning |
| --- | --- |
| `invalid_json` | Input is malformed JSON or cannot be represented as JSON values. |
| `invalid_input` | Input is missing a required argument or has an invalid argument type or value. |
| `unknown_method` | The method is unavailable on this entry point. |
| `invalid_schema` | Settings are invalid for the supplied settings format. |
| `invalid_presets` | Presets are invalid for the supplied settings or format. |
| `settings_not_started` | The handle has no settings session. |
| `unknown_key` | A patch names an undeclared setting. |
| `unsupported_platform` | A patch names a setting for another platform. |
| `invalid_value` | A patch value is invalid under its definition. |
| `unavailable` | A patch names a setting that the host lists as unavailable. |
| `unknown_preset` | The preset ID is undeclared. |
| `fix_not_eligible` | The preset no longer qualifies as a health fix. |
| `inactive_run` | A requested metrics snapshot has no matching active run. |

Empty argument objects are written as `{}`. Map ordering is insignificant.
Array ordering is part of the contract.

## Settings

The settings and presets definitions follow [settings formats 2 and 3](../docs/settings.md).
A session profile read with a minor adds a scope, a group and
`deviceDefaults` that these calls refuse, see
[profile schema 1](../docs/session.md#profile-schema-1).
A platform is `"native"` or `"web"`. Resolution uses only platform-supported
settings and replaces missing or invalid stored values with their defaults.
Extra keys in stored values are ignored. A stored value that is not an object
is treated as empty storage. Range acceptance and equality use the selectable
ticks, including the floating-point tolerances of the settings validators.
Valid stored numbers retain their JSON value.

Visibility and selected presets describe the saved values being edited by the
user. Visibility is transitive through earlier visible definitions. Hidden
values remain saved and effective according to their activation timing.
Advanced group expansion is presentation state in the shell. A preset is
selected if its platform-filtered values are non-empty and all match saved
values, including hidden values. Visible keys and selected preset IDs follow
their respective manifest array order.

Free calls:

| Method | Input | Output |
| --- | --- | --- |
| `validate_settings` | `{"format":2,"settings":[...]}` | `{"ok":true}` or `{"ok":false}` for the schema verdict. Format 3 uses the same call. |
| `validate_presets` | `{"settings":[...],"presets":[...]}` | `{"ok":true}` or `{"ok":false}` for the format-3 presets verdict, including schema validation. |
| `resolve` | `{"format":3,"settings":[...],"presets":[...],"platform":"native","saved":{...}}` | `{"ok":true,"saved":{...},"visible_keys":[...],"preset_ids":[...]}`, or a schema/presets/input error. |

For format 2, presets may be omitted or must be an empty array. Format 3
requires presets. Both formats require the saved argument, which can be null
to represent empty storage. V1 shells use `resolve` for startup values.

Session calls:

| Method | Input | Output |
| --- | --- | --- |
| `settings_start` | Same as `resolve`. | Same as `settings_state`, with effective equal to saved after resolution and empty pending maps. Starts a fresh settings session. |
| `settings_state` | `{}` | `{"ok":true,"saved":{...},"effective":{...},"reconnect":{...},"session":{...},"visible_keys":[...],"preset_ids":[...]}`. |
| `change` | `{"patch":{"key":value,...},"confirm_host":false}` | Change response below. |
| `apply_preset` | `{"id":"preset_id","confirm_host":false}` | Same response as `change`, with the preset's platform-filtered values as the patch. |
| `apply_health_fix` | `{"id":"preset_id","confirm_host":false}` | Rechecks the preset using the [health fix eligibility rules](#health) and applies it with the same response as `apply_preset`. An ineligible preset returns `{"ok":false,"error":"fix_not_eligible"}` and leaves all maps intact. |
| `begin_reconnect` | `{}` | `{"ok":true,"reconnect":{...}}` containing the promoted pending reconnect values. |
| `host_settings` | `{"values":{...},"unavailable":[...],"gestures":{...},"inUse":true,"chosen":[...]}` (only `values` required) | `{"ok":true,"send":{...},"state":{...}}`, see [the host's record](#the-hosts-record). |

A change validates the entire patch first, including each value and platform.
If any host-scoped item is touched and confirmation is false, the response is
`{"ok":false,"needs_host_confirm":true,"keys":[...]}`. Keys follow schema order.
The validation or confirmation response leaves all maps intact.

A successful change returns
`{"ok":true,"live":{...},"reconnect":{...},"session":{...}}`.
It updates saved values for all patched keys. The live map contains the changed
live values, which become effective immediately. A live edit matching the
current selectable tick retains the existing effective value. The reconnect and session
maps contain all pending values for their respective activation times. A saved
value matching the effective value at the same selectable tick clears its
pending entry. Format 2 and format 3 items with omitted `applies` default to
session activation. An empty patch or a preset with no platform-supported
values is a successful no-op. Visibility does not limit a patch.

`begin_reconnect` moves pending reconnect values into effective and clears the
reconnect map. The session map remains pending. A new settings session resolves
the latest persisted values afresh. The shell persists saved values itself.

### The host's record

`host_settings` hands the host's [settings record](../docs/session.md#host-settings-record)
to the settings of an attached [profile](#data-profiles-and-movement), and is
`profile_not_started` without one. It takes no `viewGeneration` or `nowMs`.
`state` in the reply has the shape of `settings_state`. A `values` that is not
an object, an `unavailable` or `chosen` that is not a list of strings, a
`gestures` that is not the record's object, or an `inUse` that is not a
boolean is `invalid_input` and changes nothing.

`gestures` is that object as it is, with its five members. The profile handle
keeps the last one, also over `profile_clear`: a call without it leaves it in
place, and a new `profile_start` begins without. No reply repeats it. The
[gesture service](../docs/session.md#the-hosts-gestures) obeys it from the next
call, and the next `gesture_sync` or pointer `gesture_event` draws a change.

* A value is left out, on its own, if its key is undeclared or for another
  platform, its setting has the scope `device`, or the setting refuses the
  value. It never refuses the record, and it is not a report of the key.
* The host's value wins, also for an unavailable setting: it becomes saved and
  effective, and pending reconnect and session entries for the key go.
* The exception is the player's wish. A `seat` setting that applies `live` has
  one if it started from a valid stored value or, on a phone, from
  `deviceDefaults.phone`, and the player has not changed it since. A `change`
  or preset that leaves the setting as it is, with a value equal to the wish,
  does not count as changing it. The first time the host reports the key, the
  wish is kept instead. If it differs from the host's value, it is applied like
  a change, without a question, and returned in `send`. Each key is answered
  this way at most once per `profile_start`. Other settings are never sent by
  themselves: `host` settings, and those that apply on reconnect or in the next
  session.
* A wish for an unavailable key is not sent and not lost. Reports of the key
  do not count while it is unavailable: its first is in a record that no longer
  lists it.
* When `inUse` is true, others already used the screen when this device joined
  it. All wishes are dropped before processing the record, including wishes
  from phone defaults, for unavailable keys and for keys the host has yet to
  report in this `profile_start`. The host's values win and nothing is returned
  in `send`. An absent or false `inUse` leaves the remaining wishes as they are.
  A new `profile_start` resolves the stored choices and defaults afresh.
* `chosen` names the keys whose values the player set with a control in the
  host's picture. A key counts if its setting has the scope `seat`,
  applies `live` and is available, the value in `values` fits it, and the player did not pick the
  key's wish again before its first report, which is this one; any other is
  ignored. A change that returned a value to send is the shell's to judge. For a key
  that counts, the host's value wins also over a wish: the wish is dropped and
  not returned in `send`. This applies also when `inUse` is true in the same
  record. Other wishes go on as above. A call with `chosen`
  has `chosen` in its reply: the keys that count, with their values. Only
  those are the player's choices.
* `unavailable` replaces the earlier list, and a call without it leaves that
  list in place. An unavailable setting, and every setting whose `visibleWhen`
  leads to it, leaves `visible_keys`. A setting hidden only through its parent
  can still be changed. A `change` that names an unavailable key is the error
  `unavailable`. A preset skips the key, both in `preset_ids` and when applied.
  A preset with nothing left is not selected, and applying it changes nothing.

After a record, `saved` also holds the host's values. A shell therefore stores
only what the player chooses, merged into what it had stored: the patch of a
successful `change`, the values that a successful preset sets, none of
them for another platform or an unavailable key, and the `chosen` of a
`host_settings` reply. It never stores the `saved`
map once it has called `host_settings`: the next start would take the host's
values for the player's wishes. Dropping wishes with `inUse` does not change
what the shell has stored.

## Metrics

The shell starts a metrics run on the first visible subscriber and ends it
when the last subscriber hides or the session ends. An inactive handle holds
no metric sample buffers. Starting a run initializes fresh buffers, replacing
any previous run. Stopping or dropping a handle releases those buffers.
Sampling is bounded by 50 observations per latency pool, 1024 FPS entries and
16 tracked ping entries. The caller snapshots at 4 Hz while visible. The
`Session::footprint()` Rust method and JSON `footprint` call expose retained
capacities and entry counts for lifecycle checks. The active capacity is
1240 entries (1024 FPS, 16 ping, and four latency pools of 50). Before a run
and after stop the capacity and retained count are zero.

Times are nonnegative integer microseconds on one caller-supplied monotonic
clock. Latency results and RTT arguments are milliseconds. Frame IDs, tick IDs
and run IDs are unsigned integers, with positive run IDs. Reports for
superseded or stopped runs are ignored. Input matching and deduplication of
tap IDs happen in the shell, which reports the first qualifying frame for each
tap once. The shell also provides distinct frame IDs, including local
animation, and a run's available presentation source.

| Method (session) | Input | Output |
| --- | --- | --- |
| `metrics_start` | `{"run":1,"t_us":0,"frame_basis":"presented"}` (use `"drawn"` when only draw reports are available). | `{"ok":true}` |
| `metrics_stop` | `{"run":1}` | `{"ok":true}` |
| `report_frame` | `{"run":1,"t_us":500000,"frame_id":42,"basis":"presented"}` | `{"ok":true}` |
| `track_ping` | `{"run":1,"t_us":450000,"tick":1,"variant":"plain"}` registers a sent probe before its reply. | `{"ok":true}` |
| `report_ping` | `{"run":1,"t_us":500000,"tick":1,"variant":"plain","rtt_ms":30}` (`"main"` for main-thread pongs). | `{"ok":true}` |
| `report_tap` | `{"run":1,"tap_us":500000,"t_us":550000,"basis":"presented"}` (`"estimate"` when the frame is drawn after delivery). | `{"ok":true}` |
| `footprint` | `{}` | `{"ok":true,"buffers":1240,"retained":0}` for a fresh active run; `{"ok":true,"buffers":0,"retained":0}` when inactive. |
| `metrics_snapshot` | `{"run":1,"t_us":2000000,"caps":{"display":60,"client":null,"host":30},"idle":false}` | `{"ok":true,"fps":{...},"network":{...},"game":{...},"input":{...},"health":{...}}` |

Caps use positive finite frames per second or null for unknown. A report's
timestamp and latency must be valid, including `tap_us <= t_us`. A snapshot
uses a time at least as recent as the reports in the active run. A snapshot
for a stopped or superseded run returns `inactive_run`.

All four metrics have shape
`{"state":"good","value":30,"p50":30,"p95":null,"n":3,"basis":"probe"}`.
State is `measuring` until the warm-up/sample threshold, then `good`,
`warn` or `bad` when graded. `ready` means a value is available without
a grade. Unsupported or not-yet-measured values and percentiles are null.
The value for each latency metric is its median. Counts are available during
measurement. Percentiles use nearest rank (ceil of percentile times sample
count, with ranks starting at one) over the latest 50 observations within
30 seconds, including the window's lower boundary. The median/value are
available from 3 samples, and p95 from 20.

- FPS counts distinct frame IDs within the latest 2 seconds using presented
  frames if that source is active for the run, otherwise drawn frames.
  The timestamp ring holds at most 1024 entries (480 FPS for 2 seconds plus
  headroom) and evicts its oldest entry on overflow. Entries older than 2
  seconds are pruned before snapshots.
  Repeated IDs in the ring or repetitions of the most recent frame do not
  add or extend a sample. Distinct frames must have distinct IDs within
  the run.
  Reports of the other basis do not count. Value is the count divided by 2
  after 2 seconds of warm-up, and p50 and p95 stay null. The count is n.
  The minimum known display, client and host cap determines the grade.
  Good is at least 90% of the cap, warn is at least 70%, otherwise bad.
  Idle or unknown caps suppress grading.
- Network uses plain ping RTT, including unpaired plain samples. Game uses
  max(0, main-thread RTT minus plain RTT) independently for each matched tick.
  Before sending a probe, register its tick and variant with `track_ping`.
  The caller assigns each (variant, tick) only once within the run. The
  table retains at most 16 entries, including completed halves waiting
  for their partner. A matched pair releases both entries. An entry older
  than 2 seconds from registration is evicted; at capacity the oldest
  registered entry is evicted.
  Replies for unknown or evicted entries and repeated replies are ignored.
  The first reply for a plain entry contributes Network independently of
  its partner. Pairing accepts both reply orders and contributes one Game
  observation when both halves are complete. Both metrics use basis `probe`, with good
  at most 50 ms, warn at most 100 ms, otherwise bad.
- Input uses tap to first qualifying frame. It maintains two latency pools,
  each with the same 50-sample, 30-second window. When the verified
  `presented` pool holds at least 3 samples, Input uses that pool alone with
  basis `presented`. Otherwise it combines both pools by timestamp using the
  same 50/30-second limits and basis `estimate`, including while measuring.
  A verified sample represents an effect frame and an estimate represents
  the first frame drawn after host delivery. Good is at most 100 ms, warn
  at most 200 ms, otherwise bad.

## Health

The snapshot's health object has shape
`{"link":"network","level":"bad","reason":"network","fix_ids":["low"]}`.
Reason codes name the issue (`fps`, `network`, `game`, `input`) or
`healthy` / `unavailable` when there is no issue. Level is
`good`, `warn`, `bad` or `unknown`. Link is the offending metric ID for
FPS, Network and Game, or null for unexplained Input delay and when there
is no issue.

For latency health ranking use p95 when ready, otherwise the median.
Recalculate latency severity using the same thresholds. Rank graded issues
in FPS, Network and Game by severity then by proportional miss from the
good bound. FPS miss is (0.9 × cap − FPS) / (0.9 × cap). Latency miss is
(latency − good limit) / good limit. Misses `a` and `b` compare equal when
`|a − b| <= 1e-9 × max(1, |a|, |b|)`. Break equal ranks in strip order,
FPS, Network, Game. If none of these is degraded and Input is degraded,
its delay is unexplained (link null). If none is degraded, report good
when at least one metric has a grade, otherwise unknown.

| Method (session) | Input | Output |
| --- | --- | --- |
| `set_health_hints` | `{"hints":{"fps":["low"],"network":[...]}}` | `{"ok":true}` |
| `rank_health` | `{"fps":{...},"network":{...},"game":{...},"input":{...},"caps":{"display":60,"client":null,"host":30}}` | `{"ok":true,"health":{...}}` |

Registration replaces the previous hint map. Keys are metric IDs, and hint
values are ordered arrays of preset IDs. Unknown preset IDs are ignored.
Starting a new settings session clears the registered hints.
Ranking applies the same rules in `rank_health` and `metrics_snapshot`;
the standalone call is convenient for replaying health vectors. The current
settings session supplies platform, visible keys and effective values. No
settings session means no offered presets. The standalone call expects all
six fields of each metric, with the corresponding basis, sample limits and
null percentile fields as described above.

For the identified issue, return the declared hint IDs in registration order
without duplicates. A hint is eligible only if its preset exists, its
platform-filtered values are non-empty, at least one of those keys is
currently visible, and applying it would change at least one effective value
using the settings equality rule. This filter does not apply the preset or
bypass host confirmation. No issue means an empty fix list. When a player
chooses a suggested fix, `apply_health_fix` uses the same eligibility filter
against the current settings session before applying it, including host
confirmation through the normal change operation.

## Godot binding

The native shell loads the `CouchCore` GDExtension class (a `RefCounted`).
Each instance owns a fresh core `Session`. Releasing the last reference drops
that session and any active run. The static `live_session_count() -> int`
reports the number of live instances for lifecycle tests.

- `call_json(name: String, json: String) -> String` dispatches the three
  free calls to the stateless core and the remaining calls to the instance's
  session. It returns the JSON reply as text.
- `call_value(name: String, json: String) -> Variant` performs the same dispatch
  and returns the reply as a Godot `Dictionary`, including error replies.
- `parse_json(text: String) -> Variant` decodes a JSON document, including a
  stored settings file, without changing the session. Invalid JSON returns
  `null`.

Both Variant methods decode in Rust to preserve binary64 values. Objects
become Dictionaries, arrays become Arrays, signed 64-bit integers become
Godot integers and other numbers become Godot floats. Strings, booleans
and null retain their JSON types.

Use `ClassDB.instantiate(&"CouchCore")` and dispatch with
`core.call(&"call_value", method, input_json)`, `core.call(&"call_json", method, input_json)`
or `core.call(&"parse_json", text)` in GDScript. The editor that
stages a target export may have no compatible native library, so scripts
must resolve the class by name at runtime. Tests can observe the live count
without owning an instance via
`ClassDB.class_call_static(&"CouchCore", &"live_session_count")`.

## Connection checks

`CouchNet` and `CouchQr` are `RefCounted` classes of the same extension. Neither
belongs to the shared core: they use sockets and threads. `CouchNet` has no Web
binding, and `CouchQr`'s decoder has a [Web module](#web-qr-decoder) of its own.
Resolve the classes by name at runtime, as for `CouchCore`.

### CouchNet

Gathers evidence about one host off the main thread and turns it into a verdict.
Nothing but that host is contacted.

- `start(request: String) -> bool`: JSON
  `{"host": "<IPv4 literal>", "port": n, "timeoutMs": 4500}`. The caller resolves
  names. False for anything but a canonical unicast IPv4 literal, a port outside
  1 to 65535 or a timeout outside 100 to 30000 ms (default 4500), and on a second
  call: one run per object.
- `poll() -> Variant`: null while running and once cancelled, then a Dictionary
  `{verdict, certain, facts}`, with `port` for `other_port` and `machineSeen` for
  `blocked`.
- `cancel()`: returns at once. Releasing the object also cancels.

A successful or denied connect ends the run. After any other connect result the
run waits until 1.5 s have passed for other answers, unless the host has already
answered discovery on another port. A connect that is still unanswered after 1.5 s also
ends the run when the host is outside every listed subnet and has answered neither
discovery nor ping. The timeout bounds the run.

| Verdict | Meaning | `certain` |
| --- | --- | --- |
| `reachable` | The TCP connect succeeded. TLS and HTTP are not tried. | true |
| `os_denied` | The operating system denied the connect. | true |
| `other_port` | The port failed and the host answers discovery for another one. | true |
| `no_network` | No interface with an IPv4 address other than loopback, or only mobile ones. | true |
| `not_listening` | The connect was refused and discovery names no other port. | true |
| `nothing_there` | A local address is unreachable and nothing else answers. | false |
| `blocked` | A local address is silent, but a machine answered or very likely exists. | false |
| `vpn` | The address is not local and nothing answers, though a Wi-Fi or cable subnet holds it: the route leaves through a VPN. | false |
| `other_network` | The address is not local and nothing answers, otherwise. A VPN may be up. | false |
| `unknown` | The evidence fits none of these. | false |

A host in 100.64.0.0/10, which VPNs hand out, need not be on this device's
network. Where it would be `no_network` or `other_network`, it is `unknown`.

`facts` holds `host`, `port`, `interfaces` (each `name`, `address`, `prefix` and
`kind`: `wifi`, `ethernet`, `mobile`, `vpn` or `other`), `source` (the address
the route sends from), `onLink`, `tcp` (`result`, `ms`), `discovery` (valid
replies to the [discovery request](../docs/discovery.md), sent to UDP ports 13337
to 13340 of the host) and `ping` (`result`, `ms`). `interfaces`, `source`,
`onLink` and `ping.ms` can be null. Ping is not measured on Windows or where the
system refuses the socket. The cases in
[docs/vectors/net](../docs/vectors/net) are the contract for the verdict.

### CouchQr

Decodes QR codes from 8-bit luma frames on a worker thread.

- `submit(luma: PackedByteArray, width: int, height: int) -> bool`: copies one
  frame of `width * height` bytes, row by row, and returns at once. False while a
  frame is still being decoded, when the size does not match the bytes, or when a
  side is outside 64 to 1920.
- `take() -> PackedStringArray`: the texts decoded since the last call, all of
  them. A frame adds at most one text, also when it shows several codes. A frame
  without a readable code adds nothing.

Only QR codes are read, not Micro QR. A text is reported when the code's payload is
UTF-8 of at most 2048 bytes without a zero byte. A frame wider than 1024 is scaled
down to 1024 by area averaging before it is read, so a code needs more pixels per
module in a wider frame. It is then tried darkened, sharpened and unchanged, until
one of these gives such a text. A code with a refused payload can still hide
another code in the same frame.

### Web QR decoder

`scripts/build-qr-wasm.sh` builds the same decoder, `core/qr`, as the
`qr_decoder` Wasm module. It is not part of the core module, whose size budget
covers the first load. Its one export reads one frame on the calling thread, so a
page calls it from a worker:

- `decode(luma: Uint8Array, width: number, height: number) -> string | undefined`:
  the text of a code, under the limits and preparations above. `undefined` when
  the frame has no readable text, or its size does not match the bytes or is
  outside 64 to 1920 on a side.

A panic in the decoder traps the module instead of reading as nothing. The caller
then discards the instance and starts a new one.

## Vectors

The shared JSON cases in [docs/vectors/core](../docs/vectors/core) are the
contract for these calls. Each named case replays its ordered call array in a
fresh handle. Both shell bindings can replay the same inputs and compare the
complete JSON outputs, including arrays, with JSON numeric equality.

## Pairing admission

The device's half of [pairing v1](../docs/session.md#pairing) uses
`pairing_start` and `pairing_event` on a session handle, independently of
ordinary session negotiation. The caller selects the method from the checked
reduced offer and saved credentials, opens the control socket within 10 s,
and binds a fresh handle to that socket. It owns networking, secure randomness,
storage and the UI. A returned `admitted` effect ends pairing successfully and
hands the existing socket to the caller. A new attempt must use a fresh socket
and handle. No host record goes through the ordinary session reader yet.

Call `session_start` to read the reduced offer. It returns
`{error:"seat_unavailable",code:"approval-needed",text,gameId,pairing}` for
usable v1 pairing metadata without allocating a generation. The returned
`pairing` contains `version`, `k`, `gameName`, `ask` and recognized `methods`.
Unknown method IDs and extra fields are left out. A caller selects only a
method appropriate to its transport and client kind, and may use `guest` only
with `ask:false`. An unsupported pairing version or a list of methods the
core cannot use leaves the refusal alone. Malformed pairing is `invalid_offer`.
The refusal `unavailable` without pairing metadata is also passed through.
The [offer vectors](../docs/vectors/session/pairing-offer.json) exercise the
reduced offer and ordinary refusal codes.

For a saved or scanned app host whose certificate request or pinned connection
fails, the caller may use the single unauthenticated offer probe specified in
[entry and reduced offer](../docs/session.md#entry-and-reduced-offer). Only a
valid `unavailable` refusal without `pairing` ends the attempt with the app's
own localized pairing-unavailable message and the pin and saved credential
kept. Every other result keeps the `changed-key` stop. The probe never starts
an app flow or session.

All inputs below are JSON objects with exactly the listed fields. Binary
values are the canonical unpadded base64url strings in the wire contract.
`nowMs` is the caller's monotonic integer millisecond clock, nondecreasing
within the attempt. `pairing_start` takes `mode`, `nowMs` and these fields.

| Mode | Additional fields |
| --- | --- |
| `webQr` | `k`, `scanK`, `address`, `clientId`, `requestId`, `name`, `nonce`, `s` |
| `webName` | `k`, `address`, `clientId`, `requestId`, `name` |
| `webOpen` | `k`, `address`, `deviceId`, `key` |
| `guest` | `name`, `ask` (must be false) |
| `appQr` (native) | `certificate`, `k`, `expectedK`, `address`, `tlsVerified`, `clientId`, `requestId`, `name`, `s` |
| `digits` (native) | `certificate`, `k`, `address`, `tlsVerified`, `clientId`, `requestId`, `name`, `nonce`, `claimSecret` |
| `appProof` (native) | `certificate`, `k`, `expectedK`, `address`, `tlsVerified`, `deviceId`, `secret` |

`k` is the fingerprint in the selected origin's reduced offer. `scanK` or
`expectedK` is the scanned or saved fingerprint. `address` is the finalized
canonical game origin with explicit effective port. The caller enforces the
session's endpoint policy and fixes that origin before starting. It supplies
all random values using a cryptographically secure source, including fresh
nonces for each browser proof. Do not create a request if randomness fails.

Native callers check the certificate response status, content type and
identity encoding as specified by the wire contract. They then call stateless
`pairing_certificate` with `certificate`
(the DER body, base64url) and optional `k` (scanned or saved fingerprint).
It checks the size and exact single-certificate DER envelope, computes the
whole-body hash and returns `{"ok":true,"k":"…"}`. A malformed envelope
returns `invalid_certificate`, a fingerprint mismatch `changed-key`. The TLS
implementation must validate the X.509 contents, use those exact bytes as the
sole trust anchor and verify the exact leaf and name `couch-host.internal`.
Only after doing so and reading the reduced offer inside that connection can
the caller start an app flow with `tlsVerified:true`. For digits this is
candidate trust until both confirmations. `pairing_prefix`, also native only,
takes `{admission}` and returns `{"ok":true,"prefix":"…"}` with the
16-byte admission prefix in base64url.

`pairing_event` takes `{nowMs,event}`. Event objects are:

| Type | Other fields and meaning |
| --- | --- |
| `receive` | `text`, the original complete UTF-8 text record. Optional `nonce` (fresh 32 bytes), mandatory when accepting `webChallenge`. The browser can supply it for every received record. |
| `stored` | `ok`, acknowledgement of the last `save` effect. |
| `answer` (native) | `yes`, the local digits comparison answer. The core ignores presses within 500 ms of showing it. |
| `tick` | None. Call at the deadline to expire an unanswered exchange. |
| `cancel` | None. Abandon the flow and send cancel. |
| `disconnect` | None. Abandon without sending on the lost socket. |

Successful calls return `{ok:true,effects:[...]}` and, while pairing is active,
`deadlineMs` on the same monotonic clock. Arm a one-shot timer for that
deadline and replace it after each successful call. A successful start sends
one initial record. A local argument error leaves the attempt intact. Invalid
host records, pair errors, cancellation, disconnect and timeouts end it with
`{ok:false,effects:[...]}`. A new attempt needs a new handle even after the
core has cleared the old state. `pairing_not_started`, `already_active` and
`wrong_phase` report invalid local call order. The effects are ordered:

| Type | Fields and action |
| --- | --- |
| `send` | `message`, serialize as a text admission record on this socket only. |
| `waiting` | `expiresMs`, remaining human deadline. |
| `compare` (native) | `digits` (six digits with a space), `expiresMs`. Show the comparison, with No as the initial selection. |
| `save` | Browser: `k`, `deviceId`, `key`. Native: `certificate`, `k`, `address`, `deviceId`, `secret`. Save atomically indexed by fingerprint, then acknowledge with `stored`. |
| `saveAddress` (native) | `k`, `address`. Add this verified address to the saved host after successful returning proof. |
| `pairError` | Host's validated `code` and `text`. Display text and stop. |
| `admitted` | `ticket`, `level`. Stop the pairing reader and continue with the full offer and the same control socket. |
| `close` | `reason`. Close and invalidate callbacks; discard any connection ticket. |

A native `save` failure cancels. A browser with unavailable persistent
storage keeps the key in memory for the visit, warns and acknowledges `stored`
with `ok:true` only once the in-memory copy is retained. The browser QR key
is saved before `qrProof`, and the by-name path accepts either storage or the
web challenge first, sending `webProof` only once both have arrived.

The caller rejects binary frames, invalid UTF-8 and oversized admission
frames before calling the core, with the wire contract's close codes.
It keeps the scanned secret in memory separately from the pairing
handle until admission or abandonment, never in persistent storage. On a
lost browser QR answer, try saved `webOpen` first. On `forgotten` only, a new
socket and request ID can retry `webQr` with the retained secret. Never switch
to name or guest automatically after a failed scan or saved proof. For native
QR lost before saving, retain the exact request tuple for the protocol's
recovery rule. If storage succeeded, reconnect by proving the saved credential.
On a cancel crossing admission preserve the saved credential and close the
socket. The caller must not log any of these arguments, records or effects.

The shared [pairing vectors](../docs/vectors/session/pairing.json) include
native-only cases (names beginning `native-`) which the Wasm runner reports
as skipped. Native certificate handling, digits and the app secret path are
excluded from the web core build.

## Layered sessions

The stateful calls `session_start` and `session_event` implement
[session v1](../docs/session.md) independently of settings and metrics.
They take the original wire JSON as a string where specified. A terminal
event returns `ok: false` with ordered cleanup effects, including on malformed
host traffic. A local argument error leaves the current attempt intact.
`session_start` returns `minor` only when the offer has one. What it changes
is defined by the [session minor](../docs/session.md#session-minor).
It returns `hostShaders: true` only when the offer has it and `installed`
includes it. The shell then starts its receiver with
[host shaders](../docs/session.md#host-shaders).
It returns `webTransport: true` on the same terms. Only then does it accept a
stream descriptor's [`webTransport`](../docs/session.md#webtransport) and pass it
to the shell.
For a [ticketed attempt](../docs/session.md#ticket-and-session-handoff), pass
`ticketed: true` to `session_start` after admission and after checking that the
full offer is for the selected game. Omit it or pass `false` for a host without
pairing. The flag is a JSON boolean, and a ticketed offer must negotiate minor
1 and have no `pairing` member. The caller owns the ticket and the control
socket; the core never needs the ticket value or adds it to `join`.
When WebTransport is negotiated in a ticketed attempt, a stream descriptor's
optional `webTransport` member must contain the canonical 32-byte `admission`
value, which the core preserves in the stream effect. Without a ticket it
ignores that field under the ordinary minor rules. The host can omit the
whole endpoint to use relay.
After join, the core validates and returns `level`, `screen` and `screenOpen`
records as effects, and includes the required screen `reason` in a ticketed
`screen-closed` denial. See [levels and changes during play](../docs/session.md#levels-and-changes-during-play).
Unknown fields in those records follow minor tolerance. When `ticketed` is
false, the three types and the denial's reason are unknown additions. The
caller applies the effects to its picture, sound and input.

It returns `audio: true` on the same terms. Only then does it accept a stream
descriptor's [`audio`](../docs/session.md#sound). After such a descriptor it also
takes the shell's `audio` event and passes the host's `audio` record to the
shell.
It returns `players: true` on the same terms. Only then does it accept a
`playerId` in a join event and pass the host's `playerId` in a seat effect.
The stateless `session_players` call parses the original player list text.
See [player selection](../docs/session.md#player-selection) for the fields,
limits and reconnect flow.
With a negotiated minor, a refused offer may return `text` and a known `code`
with `error:"seat_unavailable"`. A host's `denied` effect may likewise include
a code. See [refusals](../docs/session.md#refusals).
On either a usable or a refused minor 1 offer, `session_start` also returns
a valid [`otherPage` path](../docs/session.md#older-page) when present.
This needs no installed primitive. An invalid path is omitted.
On a minor offer, `session_start` also returns the valid members of
[`secure`](../docs/session.md#https-way) when present, including on a refused
offer. No installed primitive is needed. Invalid and unknown members are
omitted, as is the object when no members remain. The host controls when it
offers this field and the web shell checks the page's protocol before using it.
It returns `aspect: true` when the offer and `installed` both advertise it.
The join event may then include the box's aspect ratio, and an `aspect` event
may update it after `stream`. The core drops repeated values. The host's
`ending` record closes the negotiated attempt with reason `presentation` or
`disconnected`. See [picture shape](../docs/session.md#picture-shape).

For [pad input](../docs/session.md#input-and-recovery), the core checks the
ID syntax and forwards the ID unchanged. Only the host knows which controls
it supports. A `refused` result retires that request and leaves the session
open.

## Data profiles and movement

Use a separate session handle per selected B view. Drop it on fallback,
disconnect or replacement after cleanup. These calls do not negotiate a
layer or dispatch input. The [wire contract](../docs/session.md#layer-b-data-contracts)
defines the records, timing, frame identity, draw order and gestures.
See the [profile](../docs/vectors/session/profile.json) and
[movement](../docs/vectors/session/movement.json) replays.

* `profile_start` takes `{viewGeneration,text,platform,saved}` with positive
  generation and original profile text. Pass the optional Boolean
  `dragContinuity` from the negotiated attempt (default false).
  `device` is optional: `"phone"` when the shell runs on a phone, else
  `"computer"`, which is also what leaving it out means. Anything else is
  `invalid_input`. It decides whether
  [`deviceDefaults`](../docs/session.md#profile-schema-1) apply.
  Pass the attempt's `minor` only if `session_start` returned one. It turns on
  the [session minor](../docs/session.md#session-minor) tolerance for this
  handle, so `profile`, `state` and later replies lack what was ignored or
  left out. A value that is not a positive counter is `invalid_input`.
  It validates the full definition
  and starts format-3 settings atomically. Returns
  `{ok:true,profile,state}` with decoded profile and the usual
  `settings_state` reply. On `invalid_profile`, `invalid_schema`,
  `invalid_presets` or argument error the prior state remains intact.
  A successful plain `settings_start` detaches the profile.
* Remaining calls require an attached profile and take `viewGeneration`
  and `nowMs` (monotonic counter in milliseconds on the shell clock).
  Missing profile gives `profile_not_started`, wrong view gives
  `stale_generation`. Invalid updates never extend a deadline.
* `profile_choices` adds `text` (original choices record). Returns
  `{ok:true,choices}` with decoded record or `invalid_choices`.
  `profile_select` adds `kind`, `id`, `revision`. Returns
  `{ok:true,selection:{kind,id,revision}}` or `stale_choice` (absent,
  expired or replaced list), `unavailable_choice` (ID outside that list).
  Pass `selection` unchanged as the current control handle's input action
  only for a negotiated B or A view. C rejects it as `invalid_input`.
* `movement_update` adds `text` (original objects record), `receivedMs`
  (receipt time on the same clock), `appliedFrame` and `roots` (local
  receiver evidence). Return `{ok:true,objects,bindings,cancel}`. Objects
  are the validated array. Bindings, in object order, contain exactly
  `handle,generation,parent,instanceId,root,itemGeneration`. Before using
  them, honor `cancel:true` by clearing previous overrides and capture.
  Errors include `invalid_snapshot`, `stale_snapshot` (expired or older
  receipt), `stale_frame` (frame or sequence mismatch), `invalid_binding`,
  `stale_generation` (rollback or reuse of a retired or changed identity),
  `handle_limit` (over 4,096 distinct handles in the view) and `rate_limit`
  (61st accepted candidate in a rolling second). Cleanup preserves the
  generation history. No error consumes a sequence or changes that history.
* `movement_check` adds `appliedFrame` and `roots`. Check before every
  update on a new picture, before use and on a timer even when drawing
  stops. Returns `{ok:true,active,cancel}` with booleans. A backwards
  picture gives `stale_frame`. Expiry or changed evidence clears the full
  grant. `profile_clear` takes no additional fields and also invalidates
  choices. Both return `cancel:true` just once per cleared nonempty grant.
  Never wait for a host response to clean up.

For either movement call supply the exact current host frame and a fresh
array of `{instanceId,root,itemGeneration}` for the requested instances
(incoming objects for update, prior bindings for check). Order is immaterial.
Only unique matches qualify. Omit any ambiguous or missing instance.
The shell must check existing grants separately even when a new record
is invalid. Only the receiver can attest to retained identity. Host
records cannot supply these local fields.


## Prediction handoff

The prediction events on `gesture_event` use the same profile handle,
`viewGeneration` and `nowMs` as B. Follow the [handoff contract](../docs/session.md#prediction-handoff)
for per-event bounds, grants, and the ABI 1 input and output layouts.

* `prediction_take` takes `bounds`. A job returns `snapshot:{input,bindings}`
  and may include a nonempty ordered `replay:[{input,bindings},...]`.
  Submit the replay entries first, then the snapshot, at most eight
  ordinary ABI calls in one layout. Replay entries retain their captured
  tables and latest sample picture and time. Only the snapshot carries
  replies and picture evidence, using the displayed picture and
  submission time. Missing bounds at submission or an unsent sample
  token leaves queued evidence intact and returns no snapshot.
* `prediction_current` returns `current` (null when stale), describing
  only the snapshot. A changed read-only object table also invalidates
  current, including bits alone. Validate each replay output against
  its own identity and discard it. Only the snapshot output may be
  validated against current and passed to `prediction_apply`.
* Missing geometry on a sample or full evidence queues, segments or
  identity dictionaries retire the layout, keeping current grants and
  ordinary input. New down or a valid held drag move can anchor the next
  layout, subject to the four-reanchor limit per gesture. Backlog
  retirement waits for a subsequent ready take. A cancel with reason
  `suspended` resets the layout.
* A genuine failure returns `predictionFallback:true` once with
  `predictionReason` equal to `limit`, `invariant` or `invalid_batch`.
  Apply ordinary effects before stopping prediction. No such fallback
  is produced by sealing a table, waiting for bounds or retiring queued
  evidence.
