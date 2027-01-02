# Test vectors

`settings.json` supplies format-2 settings validation cases.

`settings-3.json` contains format-3 settings and presets cases. Each named case has
`settings`, `presets`, and the two expected validation results, `validSettings` and
`validPresets`. Preset validation requires a valid format-3 schema. Run
`scripts/test-settings-schema.sh` to exercise the Python validator against both
settings vector files.

## Shared client core

The named cases in `core/settings.json`, `core/metrics.json` and `core/health.json`
exercise the shared Rust core contract in [core/CONTRACT.md](../../core/CONTRACT.md).
Each case is an ordered array of calls, evaluated with a fresh session handle.
A call has a `target` of `free` or `session`, a `method`, its JSON `input`,
and the complete expected JSON response in `expected`. A runner calls the
same interfaces in order and checks the whole response. The earlier
`settings.json` and `settings-3.json` validation cases also apply to the core.
Run `scripts/test-core.sh` to replay these vectors.

The session suites under `session/` use the same call format. The gesture
vectors exercise the control and presentation handoff, and the guest
snapshot and batch vectors exercise ABI 1 input and output validation.
Each replay entry and the live snapshot are ordinary ABI 1 inputs with
separate call identities. The prediction integration tests in
`core/tests/prediction.rs` also decode and validate segmented jobs, including
historical geometry, current identity, retirement and re-anchoring.

`session/pairing-session.json` covers the admission-to-session handoff,
including the reduced offer, approval, full offer and join. It exercises
WebTransport admission, level and screen records, denials and the ordinary
minor rules for attempts without a ticket.

## Discovery messages

`net/announce.json` holds announcements, trouble messages and discovery replies, as
[discovery protocol v1](../discovery.md#discovery-protocol-v1) defines them. Each named case has
the datagram's `text`, sent as UTF-8, and what its reader makes of it in `expected`, which is
null for a refused message. An announcement case also has `from`, the sender's address. A reply's
`expected` has `id` only when the reply carries a valid one. A valid trouble message without
unknown fields is byte for byte what the native client sends for its `expected` values. Run
`scripts/test-session-boundary.sh` to replay these vectors.

## Host addresses

`net/adapters.json` gives the order of a PC's addresses in the
[host library](../host-library.md#addresses). Each named case has `adapters`, the facts that
`rank` takes, and `expected`, the `addresses` of its answer: best first, without the adapters that
cannot be offered. Run `scripts/heavy.sh host -- bash host/scripts/test.sh` to replay these
vectors.

## Scanned join links

`session/scan-links.json` gives the text of join links and what a reader of a
scanned code makes of each, as [session v1](../session.md#pasted-join-links)
describes. A case holds its text in `input`, or in `parts` to be joined, where a
`[text, count]` part is repeated. `result` has `origin`, or `resolve` and `port`
for a PC's name that the caller resolves, and is null for refused text. The
web client cannot resolve a name, so it expects `unsupported` for those.
`others` holds the origins of the further addresses that a link lists. Run
`tests/run_host_network.sh` for the native reader and `scripts/test-web.sh` for
the web one.

`session/pairing-links.json` records the [pairing QR forms](../session.md#pairing-qr-links),
including the expected scan results, older native reader behavior and the
worked examples' QR sizes in bytes and modules. The clients do not read
these vectors yet. The cases with null results must refuse the pairing link
without downgrading it to an ordinary join link.

## Connection verdicts

`net/verdicts.json` exercises the verdict function of `CouchNet`, the core extension's
check of one host. Each named case has a `platform` (the client's operating system), the
`facts` the probes gathered, and the `expected` result without its `facts`. The result
always has `verdict` and `certain`; `other_port` adds the advertised `port`, and `blocked`
adds `machineSeen`, which is `answer` when the host answered a ping or a discovery
request and `likely` when only the length of a silent connect on Linux or Android shows
that the address was resolved.

In the facts, `interfaces` is null when they could not be listed, and `onLink` is then
null too. `onLink` counts neither tunnel nor mobile subnets. When `source` is a listed
interface's address, only that interface's subnets count, so it is false when the route
leaves through a tunnel or mobile data. A ping that could not be sent is `not_measured`, which is not an
unanswered ping. Run `cargo test --manifest-path core/gdext/Cargo.toml` to replay the cases.
