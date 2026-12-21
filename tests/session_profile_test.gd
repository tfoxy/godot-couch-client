extends SceneTree
## A fixed applied picture drives the real shared gesture service. No socket,
## rendering, input echo or frame metrics are required for these checks.

const Profile = preload("res://shell/session/profile.gd")
const Fields = preload("res://shell/session/profile_fields.gd")
const FIT := Rect2(20, 10, 200, 200)
const CONTENT := Rect2(0, 0, 100, 100)
const DEFINITION := {
	"schema": 1,
	"settings": [{"key": "speed", "type": "range", "label": "Speed", "min": 1, "max": 8,
		"step": 1, "default": 2, "scope": "host", "applies": "live"}],
	"presets": [{"id": "fast", "label": "Fast", "values": {"speed": 6}}],
	"actions": [{"id": "go", "kind": "confirm", "label": "Confirm"}],
	"seats": [{"id": "02", "label": "Second seat"}],
	"gestures": {"peek": true, "drag": true, "scroll": true},
}
const TARGET := {"handle": "a", "generation": 1, "parent": null, "instanceId": "9007199254740993",
	"group": "group", "flags": 15, "order": 0, "bits": 0, "bounds": [0, 0, 100, 100],
	"pose": [1, 0, 0, 1, 0, 0], "focus": [0, 0], "lift": [0, -12]}


class OfflineAttempt extends "res://shell/session/attempt.gd":
	var events := []

	func event(data: Dictionary, _token: int = 0) -> void:
		events.append(data)


# The runner's own interpreter fixture covers the watchdog. Here we choose
# exactly which tick completes a call, including a failure during capture.
class DelayedRunner extends "res://shell/session/predictor.gd":
	var submissions := []
	var complete := false
	var polls := 0

	func _init() -> void:
		_started = true

	func submit(input: String, bindings: Array) -> bool:
		submissions.append(input.hex_decode())
		_pending = {"bindings": bindings}
		return true

	func poll(current: Variant = null) -> Dictionary:
		polls += 1
		if not complete or not busy:
			return {}
		complete = false
		var target: Dictionary = _pending.bindings[0]
		_pending = {}
		if current == null:
			return {"error": "stale_picture"}
		return {"ok": true, "redraw": false, "commands": [
			{"handle": target.handle, "generation": target.generation,
				"ops": 1, "palette": 0, "pose": [1, 0, 0, 1, 35, 0]}]}


class Receiver extends Node:
	signal movement_applied(frame: int, sequence: int)
	signal movement_invalidated

	var applied := false
	var reject := false
	var reject_once := false
	var observed := []
	var rows := []

	func enable_movement() -> void:
		pass

	func movement_picture() -> Dictionary:
		return {"frame": 7, "sequence": 1} if applied else {}

	func movement_roots(ids: Array) -> Array:
		var roots := []
		for id: String in ids:
			roots.append({"instanceId": id, "root": "r" + id, "itemGeneration": 1})
		return roots

	func movement_bounds(ids: Array) -> Array:
		observed = ids
		var roots := movement_roots(ids)
		for row: Dictionary in roots:
			row.bounds = [0, 0, 20, 20]
		return roots

	func movement_poses(ids: Array) -> Array:
		var roots := movement_roots(ids)
		for row: Dictionary in roots:
			row.pose = [1, 0, 0, 1, 0, 0]
		return roots

	func movement_apply(frame: int, table: Array) -> bool:
		if reject_once:
			reject_once = false
			return false
		if frame != 7 or reject:
			return false
		rows = table
		return true

	func movement_pick(at: Vector2, _handle: String) -> Dictionary:
		if rows.is_empty():
			return {}
		var local := at - Vector2(rows[0].drawn[4], rows[0].drawn[5])
		return {"handle": "a", "drawn": [at.x, at.y], "local": [local.x, local.y], "mapped": [local.x, local.y]}

	func movement_clear() -> void:
		rows = []


var profile := Profile.new()
var view := Receiver.new()
var sent := []
var checks := 0
var failed := false


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failed = true
		printerr("FAIL ", label)


func snapshot(sequence: int) -> void:
	check(profile.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": 7,
		"sequence": sequence, "objects": [TARGET]})), "full snapshot routed")


func touch(pressed: bool, index := 0, canceled := false, point := Vector2(120, 110)) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = point
	event.pressed = pressed
	event.canceled = canceled
	check(profile.forward(event, FIT, CONTENT, CONTENT.size, 2.0), "touch belongs to profile")


func drag(dx: float, y := 110.0) -> void:
	var event := InputEventScreenDrag.new()
	event.position = Vector2(120 + dx, y)
	check(profile.forward(event, FIT, CONTENT, CONTENT.size, 2.0), "drag belongs to profile")


func _sent(action: Dictionary, token: int) -> void:
	sent.append(action)
	check(profile.sent(token, sent.size()), "request identity assigned before send")


func _run() -> void:
	root.add_child(profile)
	root.add_child(view)
	var data := JSON.stringify(DEFINITION).to_utf8_buffer()
	check(not profile.start(1, PackedByteArray([239, 187, 191]) + data), "reject BOM")
	check(not profile.start(1, PackedByteArray([255])), "reject invalid UTF-8")
	check(profile.start(1, data), "typed profile")
	check(profile.attach(view), "receiver supports movement")
	profile.access(true)
	profile.input_requested.connect(_sent)
	check(not profile.route('{"type":"access","viewGeneration":1,"allowed":true}'), "control passes through")
	check(profile.route('{"type":"choices","viewGeneration":1,"revision":1,"actions":["go"],"seats":["02"]}'),
		"choices routed")
	check(profile.selection("seat", "02", 1).get("id") == "02", "seat ID is opaque")
	check(profile.selection("action", "go", 2).is_empty(), "stale revision")
	var fields := Fields.new()
	root.add_child(fields)
	fields.build(profile)
	fields.refresh(profile, true)
	check(fields.get_node("Seat0").visible and not fields.get_node("Action0").disabled, "available controls")
	var preset := {"id": "fast"}
	check(profile.change("apply_preset", preset, false).get("needs_host_confirm", false)
		and profile.state.saved.speed == 2, "host confirmation leaves values unchanged")
	check(profile.change("apply_preset", preset, true).live.speed == 6, "confirmed live patch")
	check(profile.change("apply_preset", preset, true).live.is_empty(), "no redundant patch")
	snapshot(1)
	check(view.rows.is_empty() and profile.pending_ids.size() == 1, "future update waits for actual picture")
	view.applied = true
	view.movement_applied.emit(7, 1)
	check(view.rows.size() == 1 and profile.active_ids == [TARGET.instanceId], "binding resolved")
	touch(true)
	profile._start_ms -= 100
	profile._timeout()
	check(view.rows[0].drawn[5] == -12 and sent.size() == 1 and sent[0].kind == "move", "peek without frame")
	touch(false)
	check(view.rows[0].drawn[5] == 0 and sent.size() == 1, "peek release is not a click")
	touch(true)
	drag(16)
	check(sent.size() == 1, "eight logical pixels do not drag")
	drag(18)
	drag(20)
	check(sent.size() == 4 and sent[1].pressed and sent[1].x == 50 and sent[1].y == 50,
		"mapped grab and every motion sent")
	profile.cancel()
	profile.cancel()
	check(view.rows.is_empty() and sent.size() == 5 and not sent[4].pressed, "one balancing release")
	profile.result({"requestId": 3, "outcome": "ok", "hostFrame": 7})
	check(sent.size() == 5 and profile.capture.is_empty(), "late outcome does not reacquire input")
	snapshot(2)
	touch(true)
	view.reject = true
	drag(20)
	check(view.rows.is_empty() and profile.capture.is_empty() and not sent.back().pressed,
		"failed redraw balances the drag")
	view.reject = false
	snapshot(3)
	touch(true)
	drag(18)
	var before := sent.size()
	touch(true, 1)
	touch(false, 1, true)
	check(profile.capture.get("pointer") == 2 and not profile._owned.has(3) and sent.size() == before,
		"canceling an ignored contact leaves the primary drag held")
	drag(20)
	touch(false)
	check(sent.size() == before + 2 and sent[before].kind == "move" and sent.back().kind == "button"
		and not sent.back().pressed and profile.capture.is_empty(), "only primary up releases the drag")
	before = sent.size()
	touch(true)
	touch(true, 1)
	touch(false, 1, true)
	check(profile._owned.is_empty() and profile.capture.is_empty() and sent.size() == before,
		"canceling a scroll contact releases both contacts without a click")
	for ending in ["move", "up", "cancel"]:
		touch(true)
		drag(18)
		before = sent.size()
		var last: Dictionary = sent.back()
		# The lifted target maps y=88 to 100 (exclusive) and y=95 to 107.
		if ending == "move":
			drag(18, 186.0)
		else:
			touch(false, 0, ending == "cancel", Vector2(138, 200))
		check(sent.size() == before + 1 and sent.back().kind == "button" and not sent.back().pressed
			and sent.back().x == last.x and sent.back().y == last.y and profile.capture.is_empty(),
			"%s releases once at the last valid position" % ending)
	view.movement_invalidated.emit()
	check(view.rows.is_empty() and profile.active_ids.is_empty(), "transport skip cancels movement")
	profile.access(false)
	fields.refresh(profile, false)
	check(profile.selection("action", "go", 1).is_empty() and fields.get_node("Action0").disabled,
		"access loss clears availability")
	check(profile.has_seat("02") and not profile.has_seat("2"), "fresh profile requires the exact seat ID")
	var attempt := OfflineAttempt.new()
	attempt._name = "Guest"
	attempt._seat = "02"
	attempt.profile = profile
	check(attempt._join_event() == {"type": "join", "name": "Guest", "seatId": "02"},
		"reconnect retains explicit seat and player name")
	attempt.fallback()
	check(attempt.events == [{"type": "disconnect"}] and not attempt._reason.is_empty(),
		"cannot downgrade an explicit seat to automatic assignment")
	attempt.free()
	interrupted_seat()
	profile.shutdown()
	fields.free()
	profile.free()
	view.free()
	prediction_cases()
	if not failed:
		print("PROFILE_OK ", checks)
	quit(1 if failed else 0)


func interrupted_seat() -> void:
	var pending := preload("res://shell/session/attempt.gd").new()
	pending.host = preload("res://shell/session/host.gd").new("https://example.com")
	var service := pending.host.core
	var offer := {"gameId": "example", "sessionVersion": 1, "streamVersions": [24],
		"autoSeat": true, "hostLobby": false, "layers": [
			{"layer": "C", "features": [{"id": "stream", "label": "Stream"}],
				"fallback": "Unavailable", "requires": ["stream"]},
			{"layer": "B", "features": [{"id": "movement", "label": "Movement"}],
				"fallback": "Unavailable", "requires": ["movement"], "schema": 1,
				"bytes": 65536, "sha256": "a".repeat(64)}]}
	var start: Dictionary = service.call(&"call", "session_start", JSON.stringify({
		"offer": JSON.stringify(offer), "installed": ["stream", "movement"], "preference": "B"}))
	check(start.get("selected") == "B", "seat change uses a profile session")
	pending.generation = start.viewGeneration
	service.call(&"call", "session_event", JSON.stringify({"viewGeneration": pending.generation,
		"event": {"type": "join", "name": "Guest"}}))
	var messages := []
	pending.closed.connect(func(_reason: String, message: String): messages.append(message))
	for access in [true, false]:
		pending.event({"type": "receive", "text": JSON.stringify({"type": "access",
			"viewGeneration": pending.generation, "allowed": access})})
		if access:
			check(pending.allowed, "access before requesting another seat")
			# Model a sent request awaiting its result without opening a socket.
			pending._seat_request = 1
			pending._requested_seat = "02"
	check(pending._seat_request == -1 and not pending.allowed, "access loss releases pending seat")
	pending.event({"type": "disconnect"})
	check(messages == [pending.INTERRUPTED_SEAT], "interrupted seat blocks automatic reconnect")
	pending.host.free()
	pending.free()


func prediction_cases() -> void:
	var saved := Input.use_accumulated_input
	Input.use_accumulated_input = true
	profile = Profile.new()
	view = Receiver.new()
	root.add_child(profile)
	root.add_child(view)
	view.applied = true
	sent.clear()
	var runner := DelayedRunner.new()
	var attempt := OfflineAttempt.new()
	check(profile.start(1, JSON.stringify(DEFINITION).to_utf8_buffer()), "prediction profile")
	profile._predictor = runner
	attempt.profile = profile
	profile.prediction_unavailable.connect(attempt._disable_prediction)
	profile.input_requested.connect(_sent)
	check(profile.attach(view, [100, 100]), "prediction receiver")
	profile.access(true)
	check(not Input.use_accumulated_input, "keep ordered native motion")
	var evidence := TARGET.duplicate()
	evidence.merge({"handle": "b", "instanceId": "9007199254740994", "group": null, "flags": 0}, true)
	check(profile.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": 7,
		"sequence": 1, "objects": [TARGET, evidence]})), "read-only evidence routed")
	touch(true)
	drag(18)
	drag(20)
	profile.prediction_tick()
	check(view.observed == [evidence.instanceId] and view.rows.size() == 1,
		"read-only bounds do not become movement rows")
	check(runner.busy and runner.submissions.size() == 1, "one outstanding prediction")
	if runner.busy:
		var bytes: PackedByteArray = runner.submissions.front()
		var events := 64 + bytes.decode_u32(40) * 112
		var requests := []
		for i in range(bytes.decode_u32(44)):
			var request := bytes.decode_u32(events + 48 * i + 12)
			if request != 0:
				requests.append(request)
		check(requests == [1, 2, 3], "all motion request IDs remain in order")
	drag(22)
	profile.prediction_tick()
	check(runner.submissions.size() == 1, "hold unsent evidence while busy")
	runner.complete = true
	profile.prediction_tick()
	check(runner.submissions.size() == 2 and runner.busy, "fresh call after stale picture")
	var normal := view.rows.duplicate(true)
	view.reject_once = true
	runner.complete = true
	profile.prediction_tick()
	check(attempt.events == [{"type": "fallback", "layer": "B"}] and view.rows == normal,
		"failed prediction restores normal rows and downgrades once")
	check(Input.use_accumulated_input and not profile.capture.is_empty() and sent.size() == 4,
		"fallback keeps active drag without an early release")
	var polls := runner.polls
	drag(24)
	touch(false)
	profile.prediction_tick()
	check(sent.size() == 6 and sent[4].kind == "move" and not sent[5].pressed
		and runner.polls == polls, "B continues, releases once and stops prediction work")
	profile.shutdown()
	attempt.free()
	profile.free()
	view.free()
	Input.use_accumulated_input = saved
