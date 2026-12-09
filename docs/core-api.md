# Couch Client coreApi 1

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
