extends SceneTree
## Fixed and advancing pictures drive the real shared gesture service without
## a socket, rendered pixels, input echo or frame metrics.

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


class ScheduledAttempt extends OfflineAttempt:
	var route_picture: Callable

	func _process(delta: float) -> void:
		route_picture.call()
		super._process(delta)


# Hold the worker reply until a chosen tick. Run real input and batch
# validation, including replay checks before live picture synchronization.
class DelayedWorker extends RefCounted:
	var jobs := []
	var complete := false
	var corrupt_replay := false

	func submit(inputs: Array[PackedByteArray]) -> bool:
		jobs.append(inputs)
		return true

	func take_reply() -> Variant:
		if not complete:
			return null
		complete = false
		var outputs: Array[PackedByteArray] = []
		var inputs: Array = jobs.back()
		for input: PackedByteArray in inputs:
			var live := outputs.size() == inputs.size() - 1
			var output := PackedByteArray()
			output.resize(72)
			output.fill(0)
			for offset in range(0, 24, 4):
				output.encode_u32(offset, input.decode_u32(offset))
			output.encode_u32(24, 1)
			output.encode_u32(32, input.decode_u32(64))
			output.encode_u32(36, input.decode_u32(68))
			output.encode_u32(40, 0 if corrupt_replay and not live else 1)
			output.encode_float(48, 1.0)
			output.encode_float(60, 1.0)
			output.encode_float(64, 35.0 if live else 15.0)
			outputs.append(output)
		return outputs

	func stop() -> void:
		pass


class DelayedRunner extends "res://shell/session/predictor.gd":
	var worker := DelayedWorker.new()
	var submissions: Array = worker.jobs
	var complete: bool:
		set(value): worker.complete = value
	var polls := 0
	var rejected := 0

	func _init() -> void:
		_started = true
		_runner = worker
		_core = ClassDB.instantiate(&"CouchCore") as RefCounted

	func poll(current: Variant = null) -> Dictionary:
		polls += 1
		var reply := super.poll(current)
		if reply.get("error") == "stale_picture":
			rejected += 1
		return reply


class Receiver extends Node:
	signal movement_applied(frame: int, sequence: int)
	signal movement_invalidated

	var applied := false
	var reject := false
	var reject_once := false
	var observed := []
	var bounds_x := 0
	var applied_x := []
	var target_generation := 1
	var rows := []
	var frame := 7
	var sequence := 1

	func enable_movement() -> void:
		pass

	func movement_picture() -> Dictionary:
		return {"frame": frame, "sequence": sequence} if applied else {}

	func movement_roots(ids: Array) -> Array:
		var roots := []
		for id: String in ids:
			roots.append({"instanceId": id, "root": "r" + id,
				"itemGeneration": target_generation if id == TARGET.instanceId else 1})
		return roots

	func movement_bounds(ids: Array) -> Array:
		observed = ids
		var roots := movement_roots(ids)
		for row: Dictionary in roots:
			row.bounds = [bounds_x, 0, 20, 20]
		return roots

	func movement_poses(ids: Array) -> Array:
		var roots := movement_roots(ids)
		for row: Dictionary in roots:
			row.pose = [1, 0, 0, 1, 0, 0]
		return roots

	func movement_apply(picture_frame: int, table: Array) -> bool:
		if reject_once:
			reject_once = false
			return false
		if picture_frame != frame or reject:
			return false
		if not table.is_empty():
			applied_x.append(table[0].drawn[4])
		rows = table
		return true

	func movement_pick(at: Vector2, _handle: String) -> Dictionary:
		if rows.is_empty() or (int(rows[0].flags) & 2) == 0:
			return {}
		var local := at - Vector2(rows[0].drawn[4], rows[0].drawn[5])
		return {"handle": "a", "drawn": [at.x, at.y], "local": [local.x, local.y], "mapped": [local.x, local.y]}

	func movement_clear() -> void:
		rows = []


class AdvancingReceiver extends Receiver:
	signal tick_finished
	var advance := true

	func _process(_delta: float) -> void:
		if not advance:
			return
		frame += 1
		sequence += 1
		movement_applied.emit(frame, sequence)
		tick_finished.emit.call_deferred()

	func drawn_x() -> float:
		return rows[0].drawn[4] if not rows.is_empty() else NAN


var profile := Profile.new()
var view := Receiver.new()
var sent := []
var checks := 0
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL ", label)


func snapshot(sequence: int, frame := 7) -> void:
	check(profile.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": frame,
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
	fields.theme = load("res://shell/ui/theme.tres")
	fields.build(profile)
	fields.refresh(profile, true)
	fields.show_page(Fields.SESSION)
	check(fields.get_node("Seats/Seat0").visible and not fields.get_node("Actions/Action0").disabled, "available controls")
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
	check(profile.selection("action", "go", 1).is_empty() and fields.get_node("Actions/Action0").disabled,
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
	prediction_cases(true)
	prediction_cases(false, true)
	prediction_cases(false, true, true)
	continued_drag(false)
	continued_drag(true)
	await advancing_prediction()
	if failures == 0:
		print("PROFILE_OK ", checks)
	else:
		printerr("Profile checks: %d passed, %d failed" % [checks - failures, failures])
	quit(1 if failures else 0)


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


func prediction_step() -> void:
	profile._drain_prediction()
	profile._submit_prediction()


func prediction_cases(change_generation := false, moving := false, corrupt := false) -> void:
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
	if moving:
		view.bounds_x += 1
	prediction_step()
	check(view.observed == [evidence.instanceId] and view.rows.size() == 1,
		"read-only bounds do not become movement rows")
	check(runner.busy and runner.submissions.size() == 1, "one outstanding prediction")
	if runner.busy:
		var bytes: PackedByteArray = runner.submissions.front().front()
		var events := 64 + bytes.decode_u32(40) * 112
		var requests := []
		for i in range(bytes.decode_u32(44)):
			var request := bytes.decode_u32(events + 48 * i + 12)
			if request != 0:
				requests.append(request)
		check(requests == [1, 2, 3], "all motion request IDs remain in order")
	if moving:
		check(runner.busy and runner.submissions[0].size() == 2
			and runner.submissions[0][1].decode_u32(44) == 0, "moving target seals samples before live input")
		runner.worker.corrupt_replay = corrupt
		if corrupt:
			drag(22) # Even a stale live reply must validate the replay.
		runner.complete = true
		profile._drain_prediction()
		profile._drain_prediction()
		check(not view.applied_x.has(15.0), "replay pose never applied")
		if corrupt:
			check(profile.prediction_reason == "invalid_batch" and attempt.events == [{"type": "fallback", "layer": "B"}]
				and not view.applied_x.has(35.0), "invalid replay falls back once before live validation")
		else:
			check(attempt.events.is_empty() and view.rows[0].drawn[4] == 35, "only the live pose applied")
		touch(false)
	else:
		drag(22)
		prediction_step()
		check(runner.submissions.size() == 1, "hold unsent evidence while busy")
		if change_generation:
			regrant_prediction(runner, attempt, evidence)
		else:
			reject_replacement(runner, attempt)
	profile.shutdown()
	attempt.free()
	profile.free()
	view.free()
	Input.use_accumulated_input = saved


func reject_replacement(runner: DelayedRunner, attempt: OfflineAttempt) -> void:
	runner.complete = true
	prediction_step()
	check(runner.submissions.size() == 2 and runner.busy, "fresh call after stale picture")
	var normal := view.rows.duplicate(true)
	view.reject_once = true
	runner.complete = true
	prediction_step()
	check(attempt.events == [{"type": "fallback", "layer": "B"}] and view.rows == normal
		and profile.prediction_reason == "replace_failed",
		"failed prediction restores normal rows and downgrades once")
	check(Input.use_accumulated_input and not profile.capture.is_empty() and sent.size() == 4,
		"fallback keeps active drag without an early release")
	var polls := runner.polls
	drag(24)
	touch(false)
	prediction_step()
	check(sent.size() == 6 and sent[4].kind == "move" and not sent[5].pressed
		and runner.polls == polls, "B continues, releases once and stops prediction work")


func regrant_prediction(runner: DelayedRunner, attempt: OfflineAttempt, evidence: Dictionary) -> void:
	# A move is queued against the old evidence while the first call is busy.
	view.target_generation += 1
	view.sequence += 2
	view.frame += 3
	view.movement_applied.emit(view.frame, view.sequence)
	check(view.rows.is_empty() and profile.capture.is_empty() and sent.size() == 5
		and sent.back().kind == "button" and not sent.back().pressed, "generation change balances drag")
	runner.complete = true
	prediction_step()
	check(runner.rejected == 1 and runner.submissions.size() == 1 and view.rows.is_empty(),
		"discard stale reply and withhold prediction until a new grant")
	check(attempt.events.is_empty() and profile._predictor == runner, "generation change keeps A")
	var fresh := TARGET.merged({"generation": 2}, true)
	check(profile.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": view.frame,
		"sequence": 2, "objects": [fresh, evidence]})), "fresh full grant")
	prediction_step()
	check(runner.submissions.size() == 1 and profile.capture.is_empty(), "grant cannot revive canceled drag")
	touch(true)
	drag(20)
	prediction_step()
	check(runner.busy and runner.submissions.size() == 2, "new drag starts prediction")
	runner.complete = true
	prediction_step()
	check(view.rows.size() == 1 and view.rows[0].generation == 2 and view.rows[0].drawn[4] == 35
		and attempt.events.is_empty(), "fresh gesture uses a predicted pose on the new generation")
	touch(false)
	check(sent.size() == 8 and sent[5].pressed and not sent[7].pressed, "fresh drag balances separately")


func continued_drag(predicting: bool) -> void:
	profile = Profile.new()
	view = Receiver.new()
	root.add_child(profile)
	root.add_child(view)
	view.applied = true
	sent.clear()
	var runner := DelayedRunner.new()
	var attempt := OfflineAttempt.new()
	check(profile.start(1, JSON.stringify(DEFINITION).to_utf8_buffer(), true), "continuity profile")
	if predicting:
		profile._predictor = runner
	attempt.profile = profile
	profile.prediction_unavailable.connect(attempt._disable_prediction)
	profile.input_requested.connect(_sent)
	check(profile.attach(view, [100, 100]), "continuity receiver")
	profile.access(true)
	var source := TARGET.merged({"drag": {"id": "d1", "held": false}})
	var held := TARGET.merged({"generation": 2, "flags": 1, "drag": {"id": "d1", "held": true}}, true)
	var evidence := TARGET.merged({"handle": "b", "instanceId": "9007199254740994", "group": null, "flags": 0}, true)
	var old := [source, evidence] if predicting else [source]
	var fresh := [held, evidence] if predicting else [held]
	check(profile.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": 7,
		"sequence": 1, "objects": old})), "drag source grant")
	touch(true)
	drag(18)
	prediction_step()
	drag(20)
	check(sent.size() == 3 and sent.front().pressed, "one press and two motions before handoff")
	var update := JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": 10,
		"sequence": 2, "objects": fresh})
	if not predicting:
		check(profile.route(update), "held grant queued before the receiver advances")
	view.target_generation = 2
	view.sequence = 3
	view.frame = 10
	view.movement_applied.emit(view.frame, view.sequence)
	if predicting:
		drag(24)
		runner.complete = true
		prediction_step()
		check(runner.rejected == 1 and runner.submissions.size() == 1 and view.rows.is_empty()
			and sent.size() == 3, "waiting clears old visuals and rejects stale work without forwarding")
		check(profile.route(update), "held grant received after the receiver advances")
	check(profile._owned.has(2) and sent.size() == 3 and view.rows.size() == 1
		and view.rows[0].generation == 2 and view.rows[0].flags == 1, "held grant keeps only the prior contact")
	drag(30, 90)
	check(sent.size() == 4 and sent.back().kind == "move" and sent.back().x == 65
		and sent.back().y == 40, "continued motion uses the pointer in presentation space")
	if predicting:
		prediction_step()
		check(runner.busy and runner.submissions.size() == 2, "same drag submits a fresh prediction")
		runner.complete = true
		prediction_step()
		check(view.rows.size() == 1 and view.rows[0].drawn[4] == 35 and profile._predictor == runner,
			"prediction can move the newly authorized holder")
	touch(false, 0, false, Vector2(156, 86))
	check(sent.size() == 5 and sent.back().kind == "button" and not sent.back().pressed
		and sent.back().x == 68 and sent.back().y == 38 and profile.capture.is_empty()
		and not profile._owned.has(2), "only physical up releases the continued drag")
	profile.shutdown()
	check(sent.size() == 5 and attempt.events.is_empty(), "no repeated release or downgrade")
	attempt.free()
	profile.free()
	view.free()


func advancing_prediction() -> void:
	var attempt := ScheduledAttempt.new()
	var receiver := AdvancingReceiver.new()
	var runner := DelayedRunner.new()
	profile = Profile.new()
	view = receiver
	attempt.profile = profile
	attempt.route_picture = func() -> void:
		snapshot(receiver.sequence + 1, receiver.frame + 1)
	attempt.add_child(profile)
	attempt.add_child(receiver)
	root.add_child(attempt)
	receiver.applied = true
	check(profile.start(1, JSON.stringify(DEFINITION).to_utf8_buffer()), "advancing profile")
	profile._predictor = runner
	check(profile.attach(receiver, [100, 100]), "advancing receiver")
	profile.access(true)
	sent.clear()
	profile.input_requested.connect(_sent)
	snapshot(1)
	touch(true)
	drag(20)

	# The deferred boundary runs after all node processing, including the receiver.
	await receiver.tick_finished
	var first_input: PackedByteArray = runner.submissions[0].back() if runner.busy else PackedByteArray()
	check(runner.submissions.size() == 1 and not first_input.is_empty()
		and first_input.decode_u32(20) == receiver.frame and first_input.decode_u32(16) == receiver.sequence,
		"one call uses the picture applied by the receiver this tick")
	var drawn := []
	var observe_draw := func() -> void: drawn.append(receiver.drawn_x())
	RenderingServer.frame_post_draw.connect(observe_draw)
	runner.complete = true
	RenderingServer.force_draw(false)
	check(drawn == [35.0], "current predicted pose at draw boundary (drawn %s, expected [35.0])" % str(drawn))
	print("Advancing picture %d drew x=%s presentation pixels" % [receiver.frame, str(drawn)])

	# This completion crosses a picture boundary before it is available.
	await receiver.tick_finished
	var held := runner.submissions.size()
	check(held == 2 and runner.busy, "next picture has one outstanding call")
	drawn.clear()
	RenderingServer.force_draw(false)
	await receiver.tick_finished
	var rejected := runner.rejected
	var ordinary := receiver.drawn_x()
	drawn.clear()
	runner.complete = true
	RenderingServer.force_draw(false)
	check(runner.rejected == rejected + 1 and not runner.busy and runner.submissions.size() == held
		and drawn == [ordinary] and ordinary != 35.0 and profile._predictor == runner,
		"draw drains a stale completion without a replacement job, pose or downgrade")
	print("Advancing picture %d drew x=%s presentation pixels with %d stale reply rejected" % [
		receiver.frame, str(drawn), runner.rejected - rejected])
	RenderingServer.frame_post_draw.disconnect(observe_draw)
	await process_frame
	attempt.remove_child(receiver)
	RenderingServer.force_draw(false)
	check(profile._predictor == null and not runner.ready
		and not RenderingServer.frame_pre_draw.is_connected(profile._prediction_before_draw),
		"detaching the receiver stops the runner and disconnects the draw callback")
	receiver.free()
	attempt.free()
