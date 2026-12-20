extends SceneTree

const ShellApiV2 = preload("res://shell/api/shell_api_v2.gd")
const PackSettings = preload("res://shell/storage/pack_settings.gd")
const VECTORS: String = "res://docs/vectors/core-api/metrics.json"

class LoggingApi extends ShellApiV2:
	var messages: Array[String] = []

	func log(message: String) -> void:
		messages.append(message)
		super.log(message)

# Keep the receiver's real tap, presentation and cancellation paths. Supply
# deterministic matcher answers in place of the native adapter and a live host.
class EchoApplier extends RsRustApplier:
	var runs: Array[int] = []
	var runs_at_dispose: Array[int] = []
	var granted: bool
	var minted: int
	var pending: Array[Dictionary] = []

	func _init() -> void:
		pass

	func payload_counters() -> Dictionary:
		return {}

	func dispose() -> int:
		runs_at_dispose = runs.duplicate()
		return 0

	func to_game(_x: float, _y: float) -> PackedFloat64Array:
		return PackedFloat64Array([1, 2, 3])

	func input_echo(op: Dictionary) -> Dictionary:
		match op.op:
			"run":
				runs.append(op.run)
				pending.clear()
			"mint":
				if granted:
					minted += 1
					return {"tag": {"stream_id": "stream", "run": runs.back(), "seq": minted}}
			"state":
				return {"pending": pending.size()}
			"drop":
				pending.clear()
			"present":
				var samples: Array[Dictionary] = pending
				pending = []
				return {"samples": samples}
		return {}

var _passed: int
var _failed: int
var _now_us: int
var _runs: Array[int] = []
var _first: Array[Dictionary] = []
var _second: Array[Dictionary] = []


func _initialize() -> void:
	_test.call_deferred()


func _test() -> void:
	var api: RefCounted = _new_api()
	var surface := Control.new()
	root.add_child(surface)
	var id: int = api.subscribe_metrics(surface, _record_first)
	_check(id > 0 and _runs == [1], "first visible subscriber starts run 1")
	_check(api.has_method("track_ping"), "coreApi 2 exposes track_ping")
	surface.free()
	if _failed == 0:
		await _lifecycle(api)
		await _release_during_snapshot()
		await _reentrant_run_notifications()
		await _draw_availability()
		await _stream_frames()
		_hide_during_draw()
		_stream_mirror()
		await _stream_input()
		_stream_exit()
		await _health_hints()
		var cases: Dictionary = PackSettings.new_core().call(&"parse_json", FileAccess.get_file_as_string(VECTORS))
		for name: String in cases:
			await _replay(name, cases[name])
	print("Core API metrics cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _new_api() -> RefCounted:
	_now_us = 0
	_runs.clear()
	_first.clear()
	_second.clear()
	var api: RefCounted = ShellApiV2.new("metrics-fixture", "http://localhost", "Player")
	api._start_settings({"format": 2, "settings": []})
	if api.has_method("track_ping"):
		api._metrics_clock = func() -> int: return _now_us
	api.metrics_changed.connect(_record_run)
	return api


func _lifecycle(previous: RefCounted) -> void:
	_check(_inactive(previous) and _runs == [1, 0], "freeing the only surface stops the run synchronously")
	var api: RefCounted = _new_api()
	var parent := Control.new()
	var first := Control.new()
	var second := Control.new()
	first.hide()
	second.hide()
	root.add_child(parent)
	parent.add_child(first)
	parent.add_child(second)
	_check(_inactive(api) and _runs.is_empty(), "new session has no timer or core buffers")
	var first_id: int = api.subscribe_metrics(first, _record_first)
	var second_id: int = api.subscribe_metrics(second, _record_second)
	_check(first_id > 0 and second_id > first_id and _inactive(api) and _runs.is_empty(),
		"hidden subscribers allocate no timer or core buffers")
	first.show()
	_check(_runs == [1] and _has_footprint(api, 1240, 0),
		"show starts fresh core buffers")
	await process_frame
	var timer: Timer = api._metrics_timer
	_check(timer != null and not timer.is_stopped() and timer.wait_time == 0.25,
		"active run has one repeating timer at 4 Hz")
	if timer == null:
		parent.free()
		return
	timer.paused = true
	_now_us = 250000
	api.report_draw(1, _now_us)
	timer.timeout.emit()
	_check(_first.size() == 1 and _second.is_empty() and _first[0].keys().size() == 5
		and _first[0].fps.n == 1, "snapshot reaches visible listener only, with five core fields")
	second.show()
	first.hide()
	_check(_runs == [1] and api._metrics_timer == timer, "another visible subscriber keeps the same run")
	_now_us = 500000
	timer.timeout.emit()
	_check(_first.size() == 1 and _second.size() == 1, "hidden listener receives no more snapshots")
	parent.hide()
	_check(_runs == [1, 0] and _inactive(api) and timer.is_stopped(),
		"ancestor hide stops timer and releases core buffers and samples")
	await process_frame
	_check(not is_instance_valid(timer), "stopped timer is freed")
	parent.show()
	_check(_runs == [1, 0, 2] and _footprint(api).retained == 0, "show again starts an empty new run")
	await process_frame
	api._metrics_timer.paused = true
	api.track_ping(1, 5, false)
	api.report_ping(1, 5, false, 500.0)
	api.report_draw(1, _now_us)
	_check(_footprint(api).retained == 0, "stale run draw and ping calls are ignored")
	second.free()
	_check(_runs == [1, 0, 2, 0] and _inactive(api) and api._metrics_subscribers.size() == 1,
		"freed owner unsubscribes even while active")
	api.unsubscribe_metrics(second_id)
	parent.remove_child(first)
	_check(api._metrics_subscribers.is_empty() and _inactive(api), "detached hidden owner unsubscribes")
	parent.add_child(first)
	first.show()
	_check(_inactive(api), "reattaching a detached owner requires a new subscription")
	api.unsubscribe_metrics(first_id)
	var new_id: int = api.subscribe_metrics(first, _record_first)
	api._set_metrics_active(false)
	_check(new_id > second_id and _runs == [1, 0, 2, 0, 3, 0] and _inactive(api),
		"focus loss stops the run even before its timer is attached")
	await process_frame
	_check(_inactive(api), "deferred timer start cannot resurrect a stopped run")
	api._set_metrics_active(true)
	_check(_runs.back() == 4, "focus return restarts only visible subscriptions")
	await process_frame
	api.leave("fixture finished")
	api._set_metrics_active(true)
	_check(_runs.back() == 0 and _inactive(api) and api._metrics_subscribers.is_empty()
		and api.subscribe_metrics(first, _record_first) == 0, "leave prevents any later metrics restart")
	parent.free()
	await process_frame


func _replay(name: String, steps: Array) -> void:
	var api: RefCounted = _new_api()
	var surface := Control.new()
	root.add_child(surface)
	api.subscribe_metrics(surface, _record_first)
	await process_frame
	api._metrics_timer.paused = true
	for index: int in steps.size():
		var step: Dictionary = steps[index]
		_now_us = step["t_us"]
		var method: String = step["method"]
		if method == "snapshot":
			_first.clear()
			api._metrics_timer.timeout.emit()
			var ok: bool = _first.size() == 1
			if ok:
				for key: String in step["expected"]:
					ok = ok and _first[0][key] == step["expected"][key]
			if not ok:
				printerr("Expected: %s\nActual: %s" % [step["expected"], _first])
			_check(ok, "%s step %d snapshot" % [name, index + 1])
		else:
			api.callv(method, step["args"])
	surface.free()
	_check(_inactive(api), name + " frees all sample buffers")
	await process_frame


func _release_during_snapshot() -> void:
	var api: RefCounted = _new_api()
	var surface := Control.new()
	root.add_child(surface)
	var later_ids: Array[int] = []
	var first_id: int = api.subscribe_metrics(surface, func(snapshot: Dictionary) -> void:
		_record_first(snapshot)
		api.unsubscribe_metrics(later_ids[0]))
	later_ids.append(api.subscribe_metrics(surface, _record_second))
	_check(first_id > 0 and later_ids[0] > first_id and _runs == [1],
		"two listeners can subscribe to the same visible surface")
	await process_frame
	api._metrics_timer.paused = true
	_now_us = 250000
	api._metrics_timer.timeout.emit()
	_check(_first.size() == 1 and _second.is_empty() and _runs == [1],
		"a listener released during delivery receives no snapshot")
	api.unsubscribe_metrics(first_id)
	api.unsubscribe_metrics(first_id)
	_check(_inactive(api) and _runs == [1, 0] and api._metrics_subscribers.is_empty(),
		"releasing the last listener twice stops the run once")
	api.subscribe_metrics(surface, _record_first)
	api.subscribe_metrics(surface, _record_second)
	surface.free()
	_check(_inactive(api) and _runs == [1, 0, 2, 0] and api._metrics_subscribers.is_empty(),
		"freeing one surface releases every listener on it")
	await process_frame


func _reentrant_run_notifications() -> void:
	var api: RefCounted = _new_api()
	var primary := Control.new()
	var fallback := Control.new()
	fallback.hide()
	root.add_child(primary)
	root.add_child(fallback)
	var first_runs: Array[int] = []
	var second_runs: Array[int] = []
	var show_fallback: Callable = func(run: int) -> void:
		first_runs.append(run)
		if run == 0:
			fallback.show()
	var record_second: Callable = func(run: int) -> void: second_runs.append(run)
	api.metrics_changed.connect(show_fallback)
	api.metrics_changed.connect(record_second)
	api.subscribe_metrics(fallback, _record_second)
	api.subscribe_metrics(primary, _record_first)
	primary.hide()
	_check(_runs == [1, 0, 2] and first_runs == _runs and second_runs == _runs
		and api._metrics_run == 2 and fallback.is_visible_in_tree(),
		"fallback start follows stop for every listener (second: %s, run: %d)" % [second_runs, api._metrics_run])
	api.metrics_changed.disconnect(show_fallback)
	primary.free()
	fallback.free()
	await process_frame

	api = _new_api()
	var surface := Control.new()
	root.add_child(surface)
	first_runs.clear()
	second_runs.clear()
	api.metrics_changed.connect(func(run: int) -> void:
		first_runs.append(run)
		if run > 0:
			surface.hide())
	api.metrics_changed.connect(record_second)
	api.subscribe_metrics(surface, _record_first)
	await process_frame
	_check(_runs == [1, 0] and first_runs == _runs and second_runs == _runs and _inactive(api),
		"hide during start delivers start then stop to every listener (second: %s)" % [second_runs])
	surface.free()


func _draw_availability() -> void:
	var api: RefCounted = _new_api()
	var surface := Control.new()
	root.add_child(surface)
	api.subscribe_metrics(surface, _record_first)
	await process_frame
	api._metrics_timer.paused = true
	var previous_cap: int = Engine.max_fps
	Engine.max_fps = 60
	for tick: int in range(1, 4):
		api.track_ping(1, tick, false)
		_now_us += 30000
		api.report_ping(1, tick, false, 30.0)
	_now_us = 2200000
	api._metrics_timer.timeout.emit()
	var probes: Dictionary = _first.back()
	_check(probes.fps.value == null and probes.fps.state == "measuring" and probes.fps.n == 0
		and probes.health.reason == "healthy" and probes.network.state == "good"
		and probes.network.value == 30.0 and probes.network.n == 3,
		"probe-only run leaves FPS unavailable (FPS %s, health %s)" % [probes.fps, probes.health.reason])

	api.report_draw(1, _now_us)
	_now_us += 20000
	api.report_draw(1, _now_us)
	api._metrics_timer.timeout.emit()
	var drawn: Dictionary = _first.back()
	_check(drawn.fps.value == 1.0 and drawn.fps.state == "bad" and drawn.health.reason == "fps"
		and drawn.network == probes.network and drawn.game == probes.game,
		"draws enable FPS grading without changing Network or Game")
	_now_us += 2200000
	api._metrics_timer.timeout.emit()
	_check(_first.back().fps.value == 0.0 and _first.back().fps.state == "bad",
		"an observed draw source remains available after its frames expire")

	surface.hide()
	surface.show()
	await process_frame
	api._metrics_timer.paused = true
	_now_us += 2200000
	api.track_ping(2, 1, false)
	api.report_draw(1, _now_us)
	api.report_draw(2, _now_us + 1)
	api.report_draw(2, _now_us - 2100000)
	api._metrics_timer.timeout.emit()
	_check(_first.back().fps.value == null and _first.back().health.reason == "unavailable",
		"stale, future and expired draws do not establish a source in a new run")
	Engine.max_fps = previous_cap
	surface.free()
	await process_frame


func _stream_frames() -> void:
	var api: RefCounted = _new_api()
	# Drive the staged view's applied frame and draw boundary without a live transport.
	var view: Node = api.create_render_stream_view({})
	view.set("_stream_id", "first")
	view.set("_last_applied_frame", 7)
	var surface := Control.new()
	root.add_child(surface)
	var hooks: int = RenderingServer.frame_post_draw.get_connections().size()
	api.subscribe_metrics(surface, _record_first)
	_check(RenderingServer.frame_post_draw.get_connections().size() == hooks + 1,
		"visible metrics attach one post-draw hook")
	_now_us = 100000
	RenderingServer.frame_post_draw.emit()
	api.report_draw(1, _now_us)
	api._publish_metrics(1)
	_check(_first.back().fps.n == 0 and _first.back().fps.value == null,
		"redrawing a pre-run frame and pack draw reports do not establish stream FPS")

	view.set("_last_applied_frame", 8)
	view.set("_last_applied_frame", 10)
	RenderingServer.frame_post_draw.emit()
	_now_us += 100000
	RenderingServer.frame_post_draw.emit()
	view.set("_last_applied_frame", 11)
	RenderingServer.frame_post_draw.emit()
	_now_us = 2000000
	api._publish_metrics(1)
	var fps: Dictionary = _first.back().fps
	_check(fps.basis == "presented" and fps.n == 2 and fps.value == 1.0,
		"only distinct game frames at presentation count towards FPS")
	view.set("_stream_id", "second")
	RenderingServer.frame_post_draw.emit()
	api._publish_metrics(1)
	_check(_first.back().fps.n == 3, "a new stream can reuse a frame number")
	surface.hide()
	_check(RenderingServer.frame_post_draw.get_connections().size() == hooks and _inactive(api),
		"hide releases the frame hook and samples")
	view.set("_last_applied_frame", 12)
	RenderingServer.frame_post_draw.emit()
	surface.show()
	RenderingServer.frame_post_draw.emit()
	api._publish_metrics(2)
	_check(_first.back().fps.n == 0, "frames from a hidden interval stay out of the next run")
	view.finished.emit(0)
	_check(RenderingServer.frame_post_draw.get_connections().size() == hooks,
		"finishing the view removes its hook during a run")
	view.free()
	surface.hide()
	surface.show()
	api.report_draw(3, _now_us)
	view = api.create_render_stream_view({})
	_check(_runs == [1, 0, 2, 0, 3, 0, 4] and _has_footprint(api, 1240, 0),
		"a view created during a draw-only run starts a fresh presentation window")
	var replacement: Node = api.create_render_stream_view({})
	view.finished.emit(0)
	replacement.set("_stream_id", "replacement")
	replacement.set("_last_applied_frame", 1)
	RenderingServer.frame_post_draw.emit()
	api._publish_metrics(4)
	_check(_first.back().fps.basis == "presented" and _first.back().fps.n == 1
		and RenderingServer.frame_post_draw.get_connections().size() == hooks + 1,
		"replacing a view transfers its hook without restarting a presentation run")
	api._close_metrics()
	_check(_inactive(api) and RenderingServer.frame_post_draw.get_connections().size() == hooks,
		"closing the session releases the remaining hook")
	surface.free()
	view.free()
	replacement.free()
	await process_frame


func _hide_during_draw() -> void:
	var api: RefCounted = _new_api()
	var view: Node = api.create_render_stream_view({})
	var surface := Control.new()
	root.add_child(surface)
	RenderingServer.frame_post_draw.connect(surface.hide, CONNECT_ONE_SHOT)
	api.subscribe_metrics(surface, _record_first)
	view.set("_stream_id", "stream")
	view.set("_last_applied_frame", 1)
	RenderingServer.frame_post_draw.emit()
	_check(_runs == [1, 0] and view.get("_metrics_frame") == -1 and view.get("_metrics_stream") == "",
		"hiding during post-draw stops the run and leaves frame markers cleared")
	surface.free()
	view.free()


func _stream_mirror() -> void:
	_check_mirror({}, "default mirror")
	_check_mirror({"RS_RECEIVER_RECEIVED_MAX_BYTES": "4096"}, "bounded mirror")
	var disabled: Dictionary = {"RS_RECEIVER_RECEIVED_MAX_BYTES": "0"}
	_check_mirror(disabled, "developer argument enables mirror", true)
	OS.set_environment("RS_RECEIVER_RECEIVED_MAX_BYTES", "4096")
	_check_mirror(disabled, "environment enables mirror")
	OS.unset_environment("RS_RECEIVER_RECEIVED_MAX_BYTES")


func _check_mirror(options: Dictionary, label: String, developer_override: bool = false) -> void:
	var api: RefCounted = _new_api()
	if developer_override:
		var args: Dictionary[String, String] = {"RS_RECEIVER_RECEIVED_MAX_BYTES": "4096"}
		api._developer_args = args
	var view: Node = api.create_render_stream_view(options)
	var client: RsLiveClient = view.live_client()
	var echo := EchoApplier.new()
	echo.granted = true
	view.set("_applier", echo)
	var surface := Control.new()
	root.add_child(surface)
	api.subscribe_metrics(surface, _record_first)
	client.tap(Vector2.ZERO, echo)
	var tag: Variant = api.measure_tap(1, 0, 0)
	view.set("_stream_id", "stream")
	view.set("_last_applied_frame", 1)
	RenderingServer.frame_post_draw.emit()
	api._publish_metrics(1)
	_check(echo.runs.is_empty() and tag == null and _first.back().input.value == null
		and _first.back().fps.basis == "presented" and _first.back().fps.n == 1,
		label + " keeps echo off and FPS active")
	surface.free()
	view.free()


func _stream_input() -> void:
	var api: RefCounted = _new_api()
	var view: Node = api.create_render_stream_view({"RS_RECEIVER_RECEIVED_MAX_BYTES": "0"})
	var client: RsLiveClient = view.live_client()
	var echo := EchoApplier.new()
	view.set("_applier", echo)
	var surface := Control.new()
	root.add_child(surface)
	var hooks: int = RenderingServer.frame_post_draw.get_connections().size()
	_check(echo.runs.is_empty() and view.input_presented.get_connections().is_empty()
		and api.measure_tap(0, 0, 0) == null, "a view starts with echo off")
	api.subscribe_metrics(surface, _record_first)
	api.subscribe_metrics(surface, _record_second)
	_check(echo.runs == [1] and client.input_echo_active and view.input_presented.get_connections().size() == 1,
		"two subscribers activate echo and connect input once")
	client.tap(Vector2.ZERO, echo)
	var unavailable: Variant = api.measure_tap(1, 0, 0)
	api._publish_metrics(1)
	_check(unavailable == null and _first.back().input.value == null and _first.back().input.n == 0,
		"no grant leaves the tag and Input value null")

	echo.granted = true
	client.tap(Vector2.ZERO, echo)
	_check(api.measure_tap(9, 0, 0) == null and echo.minted == 0,
		"a stale request cannot consume the current tap")
	var tag: Variant = api.measure_tap(1, 0, 0)
	_check(tag == {"stream_id": "stream", "run": 1, "seq": 1} and api.measure_tap(1, 0, 0) == null,
		"the receiver mints the pack's tag once on demand")
	echo.pending.append({"run": 1, "seq": 1, "tap_us": 1000, "present_us": 86000, "basis": "presented"})
	view.call("_echo_drop", 10)
	view.call("_echo_applied", 11)
	RenderingServer.frame_post_draw.emit()
	view.input_presented.emit(9, 1, 1000, 86000, "presented")
	_now_us = 100000
	api._publish_metrics(1)
	_check(_first.back().input.n == 0, "resync drops and stale presentations add no samples")

	for seq: int in range(2, 8):
		client.tap(Vector2.ZERO, echo)
		api.measure_tap(1, _now_us, _now_us)
		var verified: bool = seq >= 5
		echo.pending.append({"run": 1, "seq": seq, "tap_us": _now_us,
			"present_us": _now_us + (85000 if verified else 60000),
			"basis": "presented" if verified else "estimate"})
		view.call("_echo_applied", seq + 10)
		_now_us += 100000
		RenderingServer.frame_post_draw.emit()
		if seq == 4:
			api._publish_metrics(1)
			var estimated: Dictionary = _first.back().input
			_check(estimated.n == 3 and estimated.basis == "estimate" and estimated.value == 60.0,
				"delivery-only tags contribute estimated input latency")
	api._publish_metrics(1)
	var presented: Dictionary = _first.back().input
	_check(echo.minted == 7 and presented.n == 3 and presented.basis == "presented" and presented.value == 85.0,
		"matched presentations preserve receiver times and take precedence over estimates")
	client.tap(Vector2.ZERO, echo)
	echo.pending.append({"run": 1, "seq": 8, "tap_us": _now_us, "present_us": _now_us + 1, "basis": "estimate"})
	view.call("_echo_applied", 18)
	surface.hide()
	_check(echo.runs == [1, 0] and echo.pending.is_empty() and not client.input_echo_active
		and view.input_presented.get_connections().is_empty() and _inactive(api)
		and RenderingServer.frame_post_draw.get_connections().size() == hooks,
		"hide sends run zero, cancels pending presentation and frees hooks and samples")
	surface.show()
	view.input_presented.emit(1, 8, _now_us, _now_us, "presented")
	api._publish_metrics(2)
	_check(echo.runs == [1, 0, 2] and api.measure_tap(2, _now_us, _now_us) == null
		and _first.back().input.n == 0, "a new run inherits neither a tap nor a late sample")
	var replacement: Node = api.create_render_stream_view({"RS_RECEIVER_RECEIVED_MAX_BYTES": "0"})
	_check(echo.runs == [1, 0, 2, 0] and view.input_presented.get_connections().is_empty()
		and replacement.live_client().input_echo_active, "replacement moves echo to the current view")
	surface.free()
	view.free()
	replacement.free()
	await process_frame


func _stream_exit() -> void:
	var api: RefCounted = _new_api()
	var view: Node = api.create_render_stream_view({"RS_RECEIVER_RECEIVED_MAX_BYTES": "0"})
	var echo := EchoApplier.new()
	view.set("_applier", echo)
	var surface := Control.new()
	root.add_child(surface)
	api.subscribe_metrics(surface, _record_first)
	# Drive exit without starting a live connection in _ready.
	view.call("_exit_tree")
	_check(echo.runs_at_dispose == [1, 0], "view exit sends run zero before disposing the applier")
	surface.free()
	view.free()


func _health_hints() -> void:
	var api := LoggingApi.new("health-fixture", "http://localhost", "Player")
	var manifest: Dictionary = {
		"format": 3,
		"settings": [
			{"key": "show_detail", "type": "bool", "label": "Show detail", "default": false, "applies": "live"},
			{"key": "detail", "type": "bool", "label": "Detail", "default": true, "applies": "live",
				"visibleWhen": {"key": "show_detail", "equals": true}},
			{"key": "browser", "type": "bool", "label": "Browser", "default": true, "platforms": ["web"]},
			{"key": "shared", "type": "bool", "label": "Shared", "default": true, "scope": "host", "applies": "live"},
			{"key": "music", "type": "bool", "label": "Music", "default": true, "applies": "live"},
			{"key": "stable", "type": "bool", "label": "Stable", "default": true}],
		"presets": [
			{"id": "hidden", "label": "Hidden", "values": {"detail": false}},
			{"id": "browser", "label": "Browser", "values": {"browser": false}},
			{"id": "shared", "label": "Shared", "values": {"shared": false}},
			{"id": "music_off", "label": "Music off", "values": {"music": false}},
			{"id": "already", "label": "Already", "values": {"stable": true}}]}
	_check(PackSettings.save("health-fixture", {}) == OK and api._start_settings(manifest),
		"health fixture starts fresh settings")
	_now_us = 0
	api._metrics_clock = func() -> int: return _now_us
	var hints: Dictionary = {"network": ["browser", "hidden", "shared", "music_off", "shared", "already"]}
	api.set_health_hints(hints)
	_check(api.messages.is_empty() and _inactive(api), "valid hints register without starting metrics")
	var surface := Control.new()
	root.add_child(surface)
	api.subscribe_metrics(surface, _record_first)
	await process_frame
	api._metrics_timer.paused = true
	for tick: int in range(1, 4):
		api.track_ping(1, tick, false)
		_now_us += 150000
		api.report_ping(1, tick, false, 150.0)
	_check(_network_fixes(api, ["shared", "music_off"]),
		"health snapshot filters hidden, web-only and already effective presets in registered order")
	# The public manifest is a copy. A pack cannot declare a new preset by editing it.
	api.settings_manifest["presets"].append({"id": "invented", "label": "Invented", "values": {"music": false}})
	var invalid: Array[Dictionary] = [
		{"hints": {"network": ["music_off"], "fps": ["invented"]}, "reason": "unknown_preset"},
		{"hints": {"network": ["music_off"], "other": ["shared"]}, "reason": "invalid_metric"},
		{"hints": {"network": "shared"}, "reason": "invalid_preset_ids"},
		{"hints": {"network": [1]}, "reason": "invalid_preset_ids"}]
	for case: Dictionary in invalid:
		api.messages.clear()
		api.set_health_hints(case.hints)
		_check(api.messages == ["health hints refused: " + case.reason] and _network_fixes(api, ["shared", "music_off"]),
			"invalid health hints (%s) preserve previous registration" % case.reason)
	_check(api.change_settings({"show_detail": true}).get("ok", false)
		and _network_fixes(api, ["hidden", "shared", "music_off"]), "health fixes follow current visibility")
	_check(api.apply_health_fix("shared") == {"ok": false, "needs_host_confirm": true, "keys": ["shared"]}
		and _network_fixes(api, ["hidden", "shared", "music_off"]), "host fix requires confirmation")
	_check(api.apply_health_fix("shared", true).get("ok", false) and _network_fixes(api, ["hidden", "music_off"]),
		"confirmed live host fix is no longer offered")
	_check(api.apply_health_fix("music_off").get("ok", false) and _network_fixes(api, ["hidden"]),
		"live local fix is no longer offered")
	_check(api.change_settings({"show_detail": false}).get("ok", false) and _network_fixes(api, []),
		"a newly hidden preset is no longer offered")
	var before: Dictionary = api._pack_settings.state()
	var path: String = PackSettings.PATH % "health-fixture"
	var saved_before: PackedByteArray = FileAccess.get_file_as_bytes(path)
	var applied: Dictionary = api.apply_health_fix("hidden")
	_check(applied == {"ok": false, "error": "fix_not_eligible"}
		and api._pack_settings.state() == before and api.settings == before.effective
		and FileAccess.get_file_as_bytes(path) == saved_before,
		"previously offered hidden health fix is refused without editing settings (result: %s)" % str(applied))
	_check(api.change_settings({"show_detail": true}).get("ok", false) and _network_fixes(api, ["hidden"]),
		"a visible preset becomes eligible again")
	api.set_health_hints({"game": ["hidden"]})
	_check(_network_fixes(api, []), "registration replaces the entire hints map")
	api.set_health_hints({"network": ["hidden", "browser"]})
	_check(_network_fixes(api, ["hidden"]), "registration during an active run affects the next snapshot")
	api.set_health_hints({})
	_check(_network_fixes(api, []), "empty hint map clears all fixes")
	surface.free()
	_check(_inactive(api), "health hints keep no metric buffers after the surface exits")
	await process_frame


func _network_fixes(api: RefCounted, ids: Array) -> bool:
	_first.clear()
	api._metrics_timer.timeout.emit()
	return _first.size() == 1 and _first[0].health == {
		"link": "network", "level": "bad", "reason": "network", "fix_ids": ids}


func _record_first(snapshot: Dictionary) -> void:
	_first.append(snapshot)


func _record_second(snapshot: Dictionary) -> void:
	_second.append(snapshot)


func _record_run(run: int) -> void:
	_runs.append(run)


func _footprint(api: RefCounted) -> Dictionary:
	return PackSettings._call(api._pack_settings.core, "footprint", {})


func _inactive(api: RefCounted) -> bool:
	return api._metrics_timer == null and api._metrics_run == 0 \
		and _has_footprint(api, 0, 0)


func _has_footprint(api: RefCounted, buffers: int, retained: int) -> bool:
	var footprint: Dictionary = _footprint(api)
	return footprint.get("ok", false) and footprint.buffers == buffers and footprint.retained == retained


func _check(ok: bool, label: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + label)
	if ok:
		_passed += 1
	else:
		_failed += 1
