extends "res://shell/api/shell_api.gd"
## The coreApi 2 session object extends the version 1 contract.

const PackSettings = preload("res://shell/storage/pack_settings.gd")
const FRAME_WINDOW_US: int = 2000000
const RECEIVED_CAP: String = "RS_RECEIVER_RECEIVED_MAX_BYTES"

signal settings_changed(live: Dictionary, reconnect: Dictionary, session: Dictionary)
signal metrics_changed(run: int)

var settings_manifest: Dictionary = {}
var _pack_settings: PackSettings
var _settings_notifications: Array[Dictionary] = []
var _emitting_settings: bool = false
var _metrics_clock: Callable = Time.get_ticks_usec
var _metrics_subscribers: Dictionary[int, Dictionary] = {}
var _next_metrics_subscriber: int
var _next_metrics_run: int
var _metrics_run: int
var _metrics_view: RenderStreamView
var _metrics_presented: bool
var _metrics_frame_id: int
var _metrics_has_frame: bool
var _metrics_latest_us: int
var _metrics_timer: Timer
var _metrics_active: bool = true
var _metrics_closed: bool = false
var _metrics_notifications: Array[int] = []
var _emitting_metrics_run: bool = false


func _init(pack_id: String, origin: String, name: String,
		keep_screen_on: Callable = DisplayServer.screen_set_keep_on) -> void:
	super(pack_id, origin, name, keep_screen_on)
	core_api = 2


func _start_settings(manifest: Dictionary) -> bool:
	settings_manifest = PackSettings.definition(manifest)
	_pack_settings = PackSettings.new(_pack_id, settings_manifest)
	var state: Dictionary = _pack_settings.state()
	settings = state.get("effective", {})
	return state.get("ok", false)


func settings_state() -> Dictionary:
	var state: Dictionary = _pack_settings.state()
	return {"saved": state["saved"], "visible_keys": state["visible_keys"], "preset_ids": state["preset_ids"]}


func change_settings(patch: Dictionary, confirm_host: bool = false) -> Dictionary:
	return _finish_edit(_pack_settings.edit("change", {"patch": patch, "confirm_host": confirm_host}))


func apply_preset(id: String, confirm_host: bool = false) -> Dictionary:
	return _finish_edit(_pack_settings.edit("apply_preset", {"id": id, "confirm_host": confirm_host}))


func apply_health_fix(id: String, confirm_host: bool = false) -> Dictionary:
	# Visibility depends on saved choices, but a fix must change an effective value.
	# Recreate both maps for the save trial without disturbing the active metrics run.
	var current: Dictionary = _pack_settings.state()
	var trial: RefCounted = PackSettings.new_core()
	var started: Dictionary = PackSettings._call(trial, "settings_start",
		PackSettings._input(_pack_settings._definition, current["effective"]))
	if not started.get("ok", false):
		return started
	if current["saved"] != current["effective"]:
		# These choices were already confirmed. Keep even same-tick numeric edits.
		var restored: Dictionary = PackSettings._call(trial, "change",
			{"patch": current["saved"], "confirm_host": true})
		if not restored.get("ok", false):
			return restored
	var input: Dictionary = {"id": id, "confirm_host": confirm_host}
	var result: Dictionary = PackSettings._call(trial, "apply_health_fix", input)
	if not result.get("ok", false):
		return result
	var saved: Dictionary = PackSettings._call(trial, "settings_state", {})["saved"]
	if PackSettings.save(_pack_id, saved) != OK:
		return {"ok": false, "error": "save_failed"}
	return _finish_edit(PackSettings._call(_pack_settings.core, "apply_health_fix", input))


func _finish_edit(result: Dictionary) -> Dictionary:
	if not result.get("ok", false):
		return result
	# A listener can edit again and mutate the returned maps before its turn to emit.
	var notification: Dictionary = result.duplicate(true)
	notification["effective"] = _pack_settings.state()["effective"]
	_settings_notifications.append(notification)
	if _emitting_settings:
		return result
	_emitting_settings = true
	while not _settings_notifications.is_empty():
		var edit: Dictionary = _settings_notifications.pop_front()
		settings = edit["effective"]
		settings_changed.emit(edit["live"], edit["reconnect"], edit["session"])
	_emitting_settings = false
	return result


func begin_reconnect() -> Dictionary:
	var promoted: Dictionary = _pack_settings.begin_reconnect()
	# Promote reconnect keys immediately without exposing later live edits early.
	settings = settings.merged(promoted, true)
	for notification: Dictionary in _settings_notifications:
		notification["effective"].merge(promoted, true)
	return promoted


func create_render_stream_view(options: Dictionary) -> Node:
	var view := super.create_render_stream_view(options) as RenderStreamView
	if view == null or _metrics_closed:
		return view
	_release_metrics_view()
	_metrics_view = view
	view.tree_exiting.connect(_release_metrics_view)
	view.finished.connect(_release_metrics_view.unbind(1))
	if _metrics_run > 0:
		if _metrics_presented:
			_start_view_metrics()
		else:
			# The core fixes the frame source for a run. Never mix pack draws
			# and stream presentations in the same FPS window.
			_stop_metrics()
			_refresh_metrics()
	return view


func _release_metrics_view() -> void:
	if is_instance_valid(_metrics_view):
		if _metrics_run > 0:
			_stop_view_metrics()
		_metrics_view.tree_exiting.disconnect(_release_metrics_view)
		_metrics_view.finished.disconnect(_release_metrics_view.unbind(1))
	_metrics_view = null


func _start_view_metrics() -> void:
	_metrics_view._start_frame_metrics(_report_presented.bind(_metrics_run))
	# The receiver mirrors messages before decoding them, including raw echoes.
	# A nonempty process setting takes precedence over the view's merged arguments.
	if _metrics_view._receiver_args.get(RECEIVED_CAP, "") != "0" \
			or OS.get_environment(RECEIVED_CAP) not in ["", "0"]:
		return
	_metrics_view.input_presented.connect(_report_input)
	_metrics_view.set_input_echo(_metrics_run)


func _stop_view_metrics() -> void:
	_metrics_view._stop_frame_metrics()
	if _metrics_view.input_presented.is_connected(_report_input):
		_metrics_view.input_presented.disconnect(_report_input)
	_metrics_view.set_input_echo(0)


func _report_presented(run: int) -> void:
	if run != _metrics_run:
		return
	# Assign IDs across stream and view replacements within this run.
	_metrics_frame_id += 1
	var result: Dictionary = _metrics_call_now("report_frame", {
		"run": run, "frame_id": _metrics_frame_id, "basis": "presented"})
	if result.get("ok", false):
		_metrics_has_frame = true


func subscribe_metrics(surface: Control, listener: Callable) -> int:
	if _metrics_closed or _pack_settings == null or not is_instance_valid(surface) \
			or not surface.is_inside_tree() or not listener.is_valid():
		return 0
	_next_metrics_subscriber += 1
	var id: int = _next_metrics_subscriber
	_metrics_subscribers[id] = {"surface": weakref(surface), "listener": listener}
	# Multiple listeners can own the same surface. Godot compares bound callables
	# by their target method, so share the connections until its last release.
	surface.visibility_changed.connect(_refresh_metrics, CONNECT_REFERENCE_COUNTED)
	surface.tree_exiting.connect(_metrics_surface_exiting.bind(surface.get_instance_id()), CONNECT_REFERENCE_COUNTED)
	_refresh_metrics()
	return id


func unsubscribe_metrics(id: int) -> void:
	_remove_metrics_subscriber(id)
	_refresh_metrics()


func _remove_metrics_subscriber(id: int) -> void:
	if not _metrics_subscribers.has(id):
		return
	var surface: Control = _metrics_subscribers[id].surface.get_ref()
	_metrics_subscribers.erase(id)
	if is_instance_valid(surface):
		surface.visibility_changed.disconnect(_refresh_metrics)
		surface.tree_exiting.disconnect(_metrics_surface_exiting.bind(surface.get_instance_id()))


func _metrics_surface_exiting(owner_id: int) -> void:
	for id: int in _metrics_subscribers.keys():
		var surface: Control = _metrics_subscribers[id].surface.get_ref()
		if is_instance_valid(surface) and surface.get_instance_id() == owner_id:
			_remove_metrics_subscriber(id)
	_refresh_metrics()


func _refresh_metrics() -> void:
	if _metrics_closed or not _metrics_active:
		_stop_metrics()
		return
	var tree: SceneTree
	for id: int in _metrics_subscribers.keys():
		var subscriber: Dictionary = _metrics_subscribers[id]
		var surface: Control = subscriber.surface.get_ref()
		var listener: Callable = subscriber.listener
		if not is_instance_valid(surface) or not surface.is_inside_tree() or not listener.is_valid():
			_remove_metrics_subscriber(id)
		elif surface.is_visible_in_tree():
			tree = surface.get_tree()
	if tree == null:
		_stop_metrics()
	elif _metrics_run == 0:
		_start_metrics(tree)


func _metrics_call_now(method: String, input: Dictionary) -> Dictionary:
	var now_us: int = _metrics_clock.call()
	input["t_us"] = now_us
	var result: Dictionary = PackSettings._call(_pack_settings.core, method, input)
	if result.get("ok", false):
		_metrics_latest_us = now_us
	return result


func _start_metrics(tree: SceneTree) -> void:
	_next_metrics_run += 1
	_metrics_presented = is_instance_valid(_metrics_view)
	var result: Dictionary = _metrics_call_now("metrics_start", {
		"run": _next_metrics_run, "frame_basis": "presented" if _metrics_presented else "drawn"})
	if not result.get("ok", false):
		return
	_metrics_has_frame = false
	_metrics_frame_id = 0
	_metrics_run = _next_metrics_run
	if _metrics_presented:
		_start_view_metrics()
	# Visibility can change during tree traversal, when adding children is forbidden.
	# Recheck the run before creating the timer at the end of the traversal.
	_attach_metrics_timer.call_deferred(_metrics_run, tree)
	_notify_metrics_run(_metrics_run)


func _attach_metrics_timer(run: int, tree: SceneTree) -> void:
	if run != _metrics_run or not is_instance_valid(tree):
		return
	_metrics_timer = Timer.new()
	_metrics_timer.wait_time = 0.25
	_metrics_timer.ignore_time_scale = true
	_metrics_timer.process_mode = Node.PROCESS_MODE_ALWAYS
	_metrics_timer.timeout.connect(_publish_metrics.bind(run))
	tree.root.add_child(_metrics_timer)
	_metrics_timer.start()


func _stop_metrics() -> void:
	if _metrics_run == 0:
		return
	var run: int = _metrics_run
	_metrics_run = 0
	if _metrics_presented and is_instance_valid(_metrics_view):
		_stop_view_metrics()
	if is_instance_valid(_metrics_timer):
		_metrics_timer.stop()
		_metrics_timer.queue_free()
	_metrics_timer = null
	PackSettings._call(_pack_settings.core, "metrics_stop", {"run": run})
	_notify_metrics_run(0)


func _notify_metrics_run(run: int) -> void:
	# A listener can show or hide another surface during a notification.
	# Deliver each transition to every listener before notifying the next one.
	_metrics_notifications.append(run)
	if _emitting_metrics_run:
		return
	_emitting_metrics_run = true
	while not _metrics_notifications.is_empty():
		var next_run: int = _metrics_notifications.pop_front()
		metrics_changed.emit(next_run)
	_emitting_metrics_run = false


func _set_metrics_active(active: bool) -> void:
	_metrics_active = active
	_refresh_metrics()


func _close_metrics() -> void:
	_metrics_closed = true
	for id: int in _metrics_subscribers.keys():
		_remove_metrics_subscriber(id)
	_stop_metrics()
	_release_metrics_view()


func leave(reason: String) -> void:
	_close_metrics()
	super.leave(reason)


func _publish_metrics(run: int) -> void:
	if run != _metrics_run:
		return
	_refresh_metrics()
	if run != _metrics_run:
		return
	var display_fps: float = DisplayServer.screen_get_refresh_rate()
	var snapshot: Dictionary = _metrics_call_now("metrics_snapshot", {
		"run": run, "idle": not _metrics_has_frame, "caps": {
			"display": display_fps if display_fps > 0 else null,
			"client": Engine.max_fps if Engine.max_fps > 0 else null, "host": null}})
	if not snapshot.get("ok", false):
		return
	if not _metrics_has_frame:
		snapshot.fps.value = null
		snapshot.fps.state = "measuring"
	snapshot.erase("ok")
	for id: int in _metrics_subscribers.keys():
		# A listener can hide a surface, release a subscription or leave the session.
		if run != _metrics_run:
			return
		if not _metrics_subscribers.has(id):
			continue
		var subscriber: Dictionary = _metrics_subscribers[id]
		var surface: Control = subscriber.surface.get_ref()
		var listener: Callable = subscriber.listener
		if is_instance_valid(surface) and surface.is_visible_in_tree() and listener.is_valid():
			listener.call(snapshot.duplicate(true))


func track_ping(run: int, tick: int, main: bool) -> void:
	if run > 0 and run == _metrics_run:
		_metrics_call_now("track_ping", {"run": run, "tick": tick,
			"variant": "main" if main else "plain"})


func report_ping(run: int, tick: int, main: bool, rtt_ms: float) -> void:
	if run > 0 and run == _metrics_run:
		_metrics_call_now("report_ping", {"run": run, "tick": tick,
			"variant": "main" if main else "plain", "rtt_ms": rtt_ms})


func report_draw(run: int, t_us: int) -> void:
	if run > 0 and run == _metrics_run and not _metrics_presented and t_us <= int(_metrics_clock.call()):
		var result: Dictionary = PackSettings._call(_pack_settings.core, "report_frame", {
			"run": run, "t_us": t_us, "frame_id": t_us, "basis": "drawn"})
		# The core acknowledges but discards draws older than its current window.
		if not _metrics_has_frame and result.get("ok", false) and t_us >= _metrics_latest_us - FRAME_WINDOW_US:
			_metrics_has_frame = true


func measure_tap(run: int, _tap_us: int, _send_us: int) -> Variant:
	if run <= 0 or run != _metrics_run or not is_instance_valid(_metrics_view):
		return null
	# The native receiver timestamps the tap at recognition and the send at mint.
	return _metrics_view._take_tap_echo()


func _report_input(run: int, _seq: int, tap_us: int, present_us: int, basis: String) -> void:
	if run <= 0 or run != _metrics_run:
		return
	# The receiver matches each tag once and drops unpresented associations on resync.
	PackSettings._call(_pack_settings.core, "report_tap", {
		"run": run, "tap_us": tap_us, "t_us": present_us, "basis": basis})


func set_health_hints(hints: Dictionary) -> void:
	if _pack_settings == null:
		self.log("health hints refused: settings_not_started")
		return
	var result: Dictionary = _pack_settings.set_health_hints(hints)
	if not result.get("ok", false):
		self.log("health hints refused: " + result["error"])
