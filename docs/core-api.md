# Couch Client coreApi 1

This section is the current contract for packs running at coreApi 1. Packs that
negotiate version 2 also have the additions described in [coreApi 2](#couch-client-coreapi-2).

The shell instantiates the pack manifest's entry scene and calls `entry._shell_init(api)`
before adding the entry to the tree. The entry may configure and attach children in
`_shell_init`. Godot calls their `_ready` methods after the shell adds the entry. An entry
without a one-argument `_shell_init` is refused, and the shell returns to the hosts screen with the reason.

Access the session API and view by their members, without type annotations that depend on
shell scripts. References to `res://shell/` paths, `RsConfig`, or shell global script
classes are unsupported and may break without notice.

Packs must end sessions through `api.leave(reason)` and must never call `get_tree().quit()`.
The demo pack's test-only `--pack-quit` path is the sole exception and returns an exit
code to the acceptance runner.

## Session API

The shell passes a `RefCounted` with these members.

| Member | Meaning |
| --- | --- |
| `core_api: int` | API version, currently 1. |
| `shell_version: String` | Installed shell version. |
| `host_origin: String` | The origin selected on the hosts screen or passed as `--connect=<origin>` after Godot's `--`. In debug builds, `--host-origin=<origin>` can select the host when `--connect` is absent, and `--pack-base=<url>` can serve the pack separately. |
| `player_name: String` | The name saved in `user://settings.json`. The default is the device model, or `Couch player` for an empty or generic model name. Names are trimmed and limited to 32 characters. In debug builds, `--player-name=<name>` overrides the name for the session while leaving the saved setting unchanged. |
| `config(key: String, fallback: String = "") -> String` | Reads a developer override, then returns the fallback if unset. |
| `settings: Dictionary` | Pack settings resolved against the manifest at session start. |
| `safe_area() -> Rect2i` | The display's safe area in main-window coordinates. |
| `set_keep_screen_on(on: bool)` | Sets whether the screen stays awake for the session. The host screen preference defaults to on and the shell restores the display timeout on return to Hosts. |
| `leave(reason: String)` | Ends the session. The shell removes the pack entry and shows the reason on the hosts screen. |
| `log(text: String)` | Prints a line prefixed with `[pack] `. |
| `data_dir(name: String) -> String` | Creates and returns an absolute, writable path under `user://pack-data/<packId>/<name>`. The name must be a single segment matching `^[a-z0-9][a-z0-9_-]{0,31}$`. An invalid name or a directory error is logged and returns `""`. |
| `create_render_stream_view(options: Dictionary) -> Node` | Creates a view. The pack adds it to the tree. Options must have `RS_RECEIVER_*` keys and string values. An invalid option is logged and returns `null`. |

Developer configuration uses the first nonempty value in this order. The process environment
comes first, then `--rs-env=KEY=VALUE` after Godot's `--`. For duplicate arguments the last
value wins. `config()` uses its fallback next. A view uses the options provided to
`create_render_stream_view()` as its defaults.

The shell saves settings atomically in `user://pack-settings/<packId>.json`. Keys removed from
the manifest and values that fail the current schema are silently discarded when resolving settings.
Missing values take their manifest defaults. Changes made in the settings screen take effect
at the next session start. This API version has no live-change signal.

On Android, the shell frees the session entry when the app goes to the background. It
reconnects to the same host when the app returns and creates a new entry if the pack is
still current.

## Render stream view

| Member | Meaning |
| --- | --- |
| `fit_presentation: bool` | Set before adding the view to fit the host presentation inside the window. |
| `live_client() -> RefCounted` | Returns the receiver's live client. Set its `origin: String`, connect to `tapped(screen_pos: Vector2, item: int, game_pos: Vector2)`, and call `connect_descriptor(descriptor: Dictionary) -> Error` before adding the view. |
| `first_frame` | Emitted once, at the first acknowledgment with stage `submitted`. |
| `finished(code: int)` | Emitted when the receiver finishes. The pack can respond to this signal to end the session. |
| `debug_state_json() -> String` | The receiver's resolved state as JSON for tests and digests. Returns `""` before the applier exists. |

The view redacts the live token from its log lines. Its final state remains available after
`finished` until the view exits the tree, where it disposes the applier.

# Couch Client coreApi 2

The shell supports versions 1 and 2. The manifest's inclusive `coreApi` range determines
the version passed to `_shell_init`. The shell selects the highest version it shares
with the pack. For example, `{min: 1, max: 1}` selects 1, while `{min: 2, max: 2}` and
`{min: 1, max: 2}` both select 2. If the ranges have no version in common, the hosts
screen tells the player whether the app or host pack needs updating.

The version 2 session object has `core_api == 2`, all the version 1 members and the
additional members below. Code in a pack supporting both versions can check `api.core_api`
inside `_shell_init` before using the version 2 additions.

## Settings

The manifest describes the settings and presets as specified in [pack-format.md](pack-format.md).
In version 2, `settings` is the effective value map for the running entry. The saved values
may include pending edits that will apply on reconnect or at the next session. Read these
maps and use the methods below for edits.

| Member | Meaning |
| --- | --- |
| `settings_manifest: Dictionary` | The pack's settings manifest with `format`, `settings` and `presets` (empty for format 2). |
| `settings_state() -> Dictionary` | Returns `{saved, visible_keys, preset_ids}`. `saved` contains the stored choices for this platform, including hidden values. `visible_keys` contains the currently applicable settings in manifest order. `preset_ids` contains selected preset IDs in manifest order. |
| `change_settings(patch: Dictionary, confirm_host: bool = false) -> Dictionary` | Validates and saves the entire key/value patch atomically. |
| `apply_preset(id: String, confirm_host: bool = false) -> Dictionary` | Applies the preset's platform-supported values through the same change operation. |
| `apply_health_fix(id: String, confirm_host: bool = false) -> Dictionary` | Rechecks a [suggested preset](metrics.md#health) against the current settings. If eligible, applies it with the same host confirmation and result as `apply_preset`. Otherwise returns `{ok: false, error: "fix_not_eligible"}` without saving or emitting `settings_changed`. |
| `settings_changed(live: Dictionary, reconnect: Dictionary, session: Dictionary)` | Emitted once per successful change after updating effective live values. `live` contains changed live keys, and the other maps contain all pending reconnect and session values. |
| `begin_reconnect() -> Dictionary` | Promotes the pending reconnect values into `settings` and returns those values. Call before reopening the pack's transport. |

Successful edits return `{ok: true, live, reconnect, session}`. If an edit touches a
host-scoped setting without confirmation it returns `{ok: false, needs_host_confirm: true,
keys: [...]}`. Ask the player to confirm the impact on the host before retrying with
`confirm_host = true`. Invalid edits return `{ok: false, error}`. Failed and unconfirmed
edits leave both saved and effective values intact.

Apply the live values from `settings_changed` immediately. If a listener makes another
edit, all listeners receive the current change before the next change is emitted.
Reverting a pending key to its effective value clears that pending edit. Session values
take effect when a new entry is created. For format 2, and for format 3 items omitting
`applies`, the activation time is `session`.

## Metrics and health

Metrics are an optional performance readout for the player's current session. See
[metrics.md](metrics.md) for the snapshot fields, units, thresholds and health hints.

| Member | Meaning |
| --- | --- |
| `subscribe_metrics(surface: Control, listener: Callable) -> int` | Subscribes the listener to snapshots using the surface's visibility in the tree. Subscribe after the surface enters the tree. Retain the returned positive ID to unsubscribe. A detached surface or ended session returns 0. |
| `unsubscribe_metrics(id: int)` | Releases a subscription. Releasing it again is harmless. |
| `metrics_changed(run: int)` | A positive run ID starts probes, and 0 stops them. |
| `track_ping(run: int, tick: int, main: bool)` | Registers a probe immediately before the pack sends it. The shell records the send time on its monotonic clock. |
| `report_ping(run: int, tick: int, main: bool, rtt_ms: float)` | Reports a ping RTT in milliseconds, using the same tick for the plain and main-thread probes. |
| `report_draw(run: int, t_us: int)` | Reports a drawn frame for a pack supplying its own draw observations. Use its unique monotonic draw timestamp in microseconds. |
| `measure_tap(run: int, tap_us: int, send_us: int) -> Variant` | Returns the current tap's optional `{stream_id, run, seq}` tag once. Returns `null` for a stopped or stale run, or when no tag is available. |
| `set_health_hints(hints: Dictionary)` | Replaces the mappings from metric IDs to arrays of declared preset IDs. An empty dictionary clears the hints. Invalid mappings are refused with a logged reason and leave the previous mappings intact. |

The first visible subscribed surface starts a fresh run. Only visible subscribers receive
snapshots, at 4 Hz. When the last surface hides or the app loses focus, pauses, leaves the
session or replaces the entry, the shell stops the run and releases its sample buffers.
Detached surfaces are automatically unsubscribed. If a subscribed surface becomes visible
again while the app is active, a fresh run starts. Keep the readout off by default, and
start and stop the pack's own probes in response to `metrics_changed`. Ignore results for
old runs. The shell ignores reports for stopped or superseded runs.

### Render stream metrics

The most recently created render stream view supplies FPS automatically. Create the
view before subscribing when possible. Creating it during a draw-only run starts a
fresh run because the core uses one frame source per run. Replacing a stream view
in the same run transfers measurement to the new view. The shell ignores `report_draw`
in a stream run and stops observing a view when it finishes or exits the tree.

Input requires `RS_RECEIVER_RECEIVED_MAX_BYTES` set to `"0"` on the view with
no override that enables recording of received messages.
In the live client's `tapped` handler, call `measure_tap` just before sending the
input. Pass the current run and the tap and send times in monotonic microseconds.
The native receiver uses its own tap recognition time and the time of the call.
Include a returned tag unchanged with that input. If the result is `null`, send
the input as usual without a tag. The shell and receiver handle echo negotiation,
matching and cleanup. A pack receives Input measurements through snapshots.
