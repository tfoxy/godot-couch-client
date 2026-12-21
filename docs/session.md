# Session v1

A layered session plays a render stream without mounting a pack. Session,
profile schema, predictor ABI and render stream have independent versions.
PCK format and coreApi versions do not participate. The shell owns HTTP,
sockets, receiver submission, artifact loading and resource cleanup. The
[shared core](../core/CONTRACT.md) selects layers and drives control messages.
[Executable examples](vectors/session/v1.json) use one handle per case.

## Encoding and limits

Each offer and each control text message is one UTF-8 JSON object, at most
16,384 bytes including whitespace. Reject invalid UTF-8 before calling the
core. Pass the original text without parsing or trimming. At most eight nested
containers including the root, 64 unique members per object, 64 elements per
array. Duplicate keys, trailing documents and structural overflow invalidate
the entire record, even in optional data. Fields are required and exhaustive
unless specified. Object order is immaterial. Use JSON booleans and finite
numbers. Counters, sizes and versions are integral numbers in 0…4294967295.
Do not wrap counters. IDs are 1…64 ASCII bytes from `A-Za-z0-9._:-`.
Display strings are nonblank plain text up to 256 UTF-8 bytes without control
characters. Render them literally. Descriptor paths have the same text rules
with a 2048-byte limit. The wire uses camelCase keys except inside the existing render-stream echo tag.

## Offer

GET `/client/session/offer.json` before each attempt. For example,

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
on the offer warrants previous-client guidance. Never switch automatically.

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
A preference change starts a new attempt.

## Control

Open one control WebSocket at `/client/session/control` for the attempt.
Keep it open during play. The shell calls `session_event` with
`{viewGeneration, event}`. Every event has a `type` plus the fields below.
Use the generation returned by start, including on queued callbacks.
Process returned `effects` in array order. A `send` effect contains a
`message` object to serialize compactly as one control record. A failed
send, socket loss or invalid text encoding requires a disconnect event.
Never retry a send within the attempt.

Every wire record in either direction contains `type` and `viewGeneration`
plus exactly the listed fields. Bind the generation to the connection.
It starts at 1 and increases on every successful start on this handle.
The server echoes it even before allocating an attempt ID.

| Shell event | Additional fields | Action |
| --- | --- | --- |
| `join` | `name` (display string) | Optionally include `seatId` on a B or A seat change. Once after opening, send `join` with name, selected `layer`, `sessionVersion:1`, `streamVersion:24`, `shaderMode:"parametersOnly"`. Both receivers must enforce this shader mode. |
| `receive` | `text` | Decode one raw host record below after join. |
| `submitted` | `displayedRevision` | Report actual receiver submission for this stream with its exact presentation revision. |
| `input` | `displayedRevision`, `action`, optional `inputEcho` | With access and a matching submission, send `input` with those fields plus `sequence` and `requestId`. |
| `settings` | `values` | With seat and access, send `settings` with the same values. |
| `fallback` | `layer` | Strict downgrade. Emit `{type:"discardAbove",layer}` to remove all higher state and stop its work. After join also send `fallback` with layer. |
| `leave` | none | Send `leave` with no additional fields if joined, then finish with reason `left`. |
| `disconnect` | none | Finish with reason `disconnected`. |

Host records pass through as typed shell effects after validation, except
where specified. Only `seat`, `stream` and `attempt` establish identity.
A replacement seat or stream requires a new attempt.

| Host type | Additional fields | Handling |
| --- | --- | --- |
| `progress` | `text` (display string) | Show progress. |
| `denied` | `text` (display string) | Report refusal and terminate with `denied`. |
| `attempt` | `attemptId` (ID) | Retain internally. Repetition is harmless. A changed ID is invalid. |
| `seat` | `seatId` (ID) | Assign once. Host owns routing. |
| `access` | `allowed` (boolean) | Initially false. Revocation emits release before access, cancels pending requests and allows continued viewing. |
| `stream` | `descriptor`, `presentationRevision` | Once after seat. Hand off to the shell's relay checks before receiver startup. |
| `settings` | `values` | After seat, report host-effective values. |
| `result` | `requestId`, `outcome`, `hostFrame` | Resolve one issued input. Outcome is `ok`, `refused` or `accessDenied`. Host frame is a counter, 4294967295 if unknown. Ignore duplicates and canceled results. |

The host binds one presentation revision (a counter) to the stream for the
lifetime of this attempt. It sends the revision from the same ready host view
as the descriptor. Attach the generation and revision to that receiver's
submission callback. Never infer a revision from dimensions or callback order.
A host presentation change, including a resize or equal-size replacement,
invalidates that stream. The host stops accepting input, closes control and
the shell reconnects with a new generation. Local window resizing alone does
not change the host revision.

Descriptor fields are `url` and `resourceBase` (relay paths), `token` (ID),
`protocol:24` and `presentation:[width,height]` (each 1…99999). An optional boolean
`inputEcho` advertises receiver support and defaults to false. Only use the
seat relay. The core checks field shape. The shell handles endpoint policy.
Settings values are an object from setting IDs to booleans, finite numbers
or display strings. The host validates supported keys and values. Send only
effective changes after any required host-wide confirmation. Apply reconnect
and session settings at their respective boundaries.

After both the first submission and attempt ID, in either order, emit one
`send` of `firstFrame` with `attemptId`. A redraw or received packet cannot
establish submission. The host deduplicates by connection and attempt.

### Input and recovery

Actions are closed objects with `kind` and the following additional fields.

| Kind | Fields |
| --- | --- |
| `move` | `x`, `y` in presentation pixels |
| `button` | `x`, `y`, `button` (`left`, `middle`, `right`), `pressed` (boolean) |
| `wheel` | `x`, `y`, `ticks` (+1 up or −1 down) |
| `key` | `key` (physical key ID using KeyboardEvent.code), `pressed` (boolean) |
| `pad` | `input` (device-neutral control ID such as `faceSouth` or `dpadUp`), `pressed` (boolean) |

The host maps pad IDs to game actions and refuses unsupported controls.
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
callbacks). Ignore `stale_generation` for inactive attempts, mismatched local
callbacks and older host views. A future host generation is invalid control.
Event errors include `wrong_phase`, `stale_revision` and `access_required`.
Malformed local arguments use the core's standard errors.

## Layer B data contracts

These contracts are for integration. Keep B out of the installed primitives
until the shell and receiver implement them together. C has no profile,
choice or movement traffic. B adds no executable content.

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
  preset values and visibility dependencies. The profile supplies no pack.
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
  sequence. Keep only the latest waiting snapshot. Discard a missed frame.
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
  Keep a binding across later frames only with uninterrupted identity.
  Removal, ambiguity, reparenting, generation change or mismatch invalidates
  it immediately. Clear overrides and capture before accepting a new grant.
  Require a new full snapshot and fresh resolution to bind again.
* Reject a bad update atomically. It cannot refresh prior state. Check
  prior bindings independently of incoming updates. At 500 ms without a
  refresh, on resize, replacement or access loss, clear overrides, focus
  and capture and balance a sent press exactly once. A repeated cleanup
  has no input effect. Clear pending snapshots as well on invalidation.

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
local bounds. Latch handle, generation, contact and prior focus. Map each
drawn point through the inverse displayed pose then the host pose.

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
establish success. On overflow of the 64-event prediction queue discard
prediction and continue B gesture delivery. The independent control limit
of 64 outstanding requests still applies.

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
  Root rows contain `instanceId`, `root` and `itemGeneration`. Pose rows
  add the current global host affine `pose`, without local motion. Omit
  missing or ambiguous instances individually. Synchronize on arrival,
  every applied transaction, before picking, and on a scheduled deadline.
  Never treat redraw as a newly applied picture.
* `gesture_event` takes an `event`. A `down`, `move` or `up` carries a
  positive local `pointer`, `device` (`mouse` or `touch`), logical
  coordinates `logical`, presentation coordinates `at` and receiver
  `hit` (`{handle,local,drawn,mapped}` or null). Points are pairs.
  Pick the latched handle during capture, including outside its local
  bounds. Use null `at` outside the presentation. Send `tick` after
  synchronizing on the one-shot deadline. Send `cancel` with a `reason`
  for invalidation, including `accessLost` when access ends. Shell controls
  consume input first. Non-primary mouse buttons, keyboard, pad and
  unconsumed contacts retain the usual stream input path.

Both gesture calls return `consumed`, `capture` (null or
`{pointer,handle,generation}`), `activeIds`, `pendingIds`, the earliest
absolute `nextMs` (null when idle), and ordered `effects`. Apply a
`replace` only at its exact `frame` and transaction `sequence`. Its full
`rows` table names each validated grant's identity, root, geometry, order,
flags, host pose, absolute `drawn` pose and `raised` state. On rejection
clear receiver overrides and cancel the gesture. Honor `clear`,
`capture` and `releasePointer` locally. Forward each `input` action through
the control handle without coalescing. Before the socket send, give
`gesture_event` a `sent` event with the effect's local `token` and the
allocated `requestId`. Forward each `result` with its `requestId`,
`outcome` and `hostFrame`. A `settled` entry pairs that reply with an
applied picture at the following frame. It does not report gameplay
success or count as a submission. After access loss the host owns the
wire release and the shell performs only local cleanup.

The [gesture vectors](vectors/session/gestures.json) replay these calls
in all three bindings against the [shared traces](vectors/session/replay.json).
