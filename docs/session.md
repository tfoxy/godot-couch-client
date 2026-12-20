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
| `join` | `name` (display string) | Once after opening, send `join` with name, selected `layer`, `sessionVersion:1`, `streamVersion:24`, `shaderMode:"parametersOnly"`. Both receivers must enforce this shader mode. |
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
