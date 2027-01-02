# Session metrics and health

The native session panel measures frames per second while visible. The web client can
display a shared metrics snapshot while a subscribed surface is visible and the app is active.
Measurements are off by default. Each run keeps its observations in memory.

## Snapshot

Listeners receive `{fps, network, game, input, health}` four times per second.
Each metric has `{state, value, p50, p95, n, basis}`. Values and percentiles use
frames per second for FPS and milliseconds for latency. `n` is the number of observations.
The latency `value` is the median. The latest 50 observations within 30 seconds (including
the lower boundary) contribute to nearest-rank percentiles. The median is available after
3 samples and p95 after 20. The percentile rank is the ceiling of the percentile times the
sample count, with ranks starting at one.

`state` is `measuring` during warm-up, `good`, `warn` or `bad` for graded values, and
`ready` for an ungraded value. Show "Measuring…" while warming up and leave unavailable
values as null. The `basis` identifies the source (`presented`, `drawn`, `probe` or
`estimate`). Show estimated Input values with "≈".

| Metric | Meaning | Good | Warn | Bad |
| --- | --- | --- | --- | --- |
| FPS | Distinct presented game frames (including local animation) in the last 2 seconds divided by 2. When only draw reports are available, uses drawn frames. Warm-up takes 2 seconds. The percentile fields stay null. | ≥90% of cap | ≥70% of cap | <70% of cap |
| Network | Plain ping round-trip time, including queues. Unpaired plain pings also contribute. | ≤50 ms | >50 and ≤100 ms | >100 ms |
| Game | For each matched tick, max(0, main-thread RTT minus plain RTT). This estimates host scheduling delay, including jitter. | ≤50 ms | >50 and ≤100 ms | >100 ms |
| Input | Time from local tap to the first presentation of a frame showing its effect. When only a draw following host delivery is available, the result is an estimate. | ≤100 ms | >100 and ≤200 ms | >200 ms |

The FPS grade uses the minimum known display, client and host cap. If the cap is unknown
or the game is idle, FPS is ungraded. FPS counts frames from the run's available source.

On a native render stream, the shell checks the latest applied game frame at Godot's
post-draw signal. Several transactions drawn together count once. Drawing the same
frame again adds nothing, including a frame already on screen when the readout opens.
Frame numbers can restart on a new stream. The shell disconnects the post-draw hook
when the run ends.

Input maintains separate presented and estimate sample pools, each with the same 50-sample
and 30-second limits. Once at least 3 presented samples are available, the readout uses the
presented pool alone. Otherwise it combines the pools by timestamp using the same limits
and marks the basis `estimate`. Without qualifying frame observations, Input stays null.

In the browser, input measurements require an active metrics run and receiver support.
A verified match uses the first frame showing the effect. A delivery-only match uses
the first frame after delivery. Only samples belonging to the active run contribute
to the readout.

## Reporting

The shared core supports paired plain and main-thread probes. The current session
client marks Network and Game unavailable. A measurement source uses the same tick
ID for both probes and a fresh tick for each pair.
Call `track_ping` immediately before sending each probe and report its raw RTT on reply
using `report_ping`. The shell timestamps both calls on its monotonic clock. Either reply
can arrive first. Replies without a registered probe are ignored. Registrations expire
after 2 seconds and each matched tick contributes once. Use the shell's monotonic client
clock (`Time.get_ticks_usec()` in Godot) for the microsecond timestamps passed to
`report_draw` and `report_tap`, and use integer run and tick IDs.

When the run ends, stop the probes and discard outstanding probe and
tap state. A subsequent run starts fresh.

## Health

`health` contains `{link, level, reason, fix_ids}`. The level is `good`, `warn`, `bad` or
`unknown`. The reason is one of `fps`, `network`, `game`, `input`, `healthy` or `unavailable`.
The link names the identified FPS, Network or Game issue, or is null when there is no
identified link, including an unexplained Input delay.

Health uses p95 when available for latency, otherwise the median. It ranks degraded FPS,
Network and Game by severity, then by proportional miss from the good limit. Equal ranks
follow the readout order (FPS, Network, Game). If none of these is degraded and Input is
degraded, its delay is unexplained. With no issue the health level is `good` if any metric
has a grade, otherwise `unknown`.

`set_health_hints` registers arrays of preset IDs keyed by `fps`, `network`,
`game` or `input`. The shell can offer the eligible presets as one-tap fixes for the
identified issue. A preset must have values supported on the current platform, with at
least one currently visible key, and applying it must change at least one effective value.
When the player chooses a preset from `health.fix_ids`, call `apply_health_fix(id)`.
The shell rechecks visibility against saved choices and compares the preset with the
effective values. If it returns `fix_not_eligible`, refresh the suggestions. If it requests
host confirmation, retry with `apply_health_fix(id, true)` only after the player confirms.
If no fix is available, show generic guidance for the identified issue.
