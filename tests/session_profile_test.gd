extends SceneTree
## Fixed and advancing pictures drive the real shared gesture service without
## a socket, rendered pixels, input echo or frame metrics.

const Profile = preload("res://shell/session/profile.gd")
const Fields = preload("res://shell/session/profile_fields.gd")
const PanelScene = preload("res://shell/session/panel.tscn")
const Prompt = preload("res://shell/ui/confirm_dialog.gd")
const Host = preload("res://shell/session/host.gd")
const Held = preload("res://shell/session/held_settings.gd")
const Kinds = preload("res://shell/session/setting_kinds.gd")
const Choices = preload("res://shell/storage/player_choices.gd")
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
## A seat setting with a phone default, two plain ones, one of this device, one of
## the host and one of the web, with a preset over all of them.
const CHOICES := {
	"schema": 1,
	"settings": [
		{"key": "text", "type": "enum", "label": "Text", "scope": "seat", "applies": "live",
			"options": [{"value": "normal", "label": "Normal"}, {"value": "large", "label": "Large"}],
			"default": "normal", "deviceDefaults": {"phone": "large"}},
		{"key": "controls", "type": "bool", "label": "Controls", "scope": "seat", "applies": "live",
			"default": false},
		{"key": "quiet", "type": "bool", "label": "Quiet", "scope": "seat", "applies": "live", "default": false},
		{"key": "stats", "type": "bool", "label": "Stats", "scope": "device", "applies": "live",
			"default": false},
		{"key": "speed", "type": "range", "label": "Speed", "min": 1, "max": 8, "step": 1, "default": 2,
			"scope": "host", "applies": "live"},
		{"key": "web_only", "type": "bool", "label": "Web only", "scope": "seat", "applies": "live",
			"default": false, "platforms": ["web"]},
	],
	"presets": [{"id": "all", "label": "All", "values": {"text": "large", "controls": false, "quiet": true,
		"stats": true, "speed": 6, "web_only": true}}],
	"actions": [],
	"seats": [],
	"gestures": {"peek": true, "drag": true, "scroll": true},
}
## What a host that has not been told anything reports.
const PLAIN := {"text": "normal", "controls": false, "quiet": false, "speed": 2}
const TARGET := {"handle": "a", "generation": 1, "parent": null, "instanceId": "9007199254740993",
	"group": "group", "flags": 15, "order": 0, "bits": 0, "bounds": [0, 0, 100, 100],
	"pose": [1, 0, 0, 1, 0, 0], "focus": [0, 0], "lift": [0, -12]}


class OfflineAttempt extends "res://shell/session/attempt.gd":
	var events := []

	func event(data: Dictionary, _token: int = 0) -> void:
		events.append(data)


# The real attempt, core handle and profile, with the socket and the receiver left
# out: what would go on the wire is kept.
class WireAttempt extends "res://shell/session/attempt.gd":
	var wire := []

	func _send(message: Dictionary) -> Error:
		wire.append(JSON.parse_string(JSON.stringify(message)))
		return OK

	func _open_view(effect: Dictionary) -> void:
		revision = effect.presentationRevision

	func sent(type: String) -> Array:
		return wire.filter(func(message: Dictionary) -> bool: return message.type == type)

	func wishes() -> Array:
		return sent("settings").map(func(message: Dictionary) -> Dictionary: return message.values)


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


class CountedProfile extends "res://shell/session/profile.gd":
	var clock := 0
	var calls := {}
	var last_sync := {}

	func _now() -> int:
		return clock

	func _invoke(method: String, args: Dictionary) -> Dictionary:
		calls[method] = int(calls.get(method, 0)) + 1
		if method == "gesture_sync":
			last_sync = args.duplicate(true)
		return super(method, args)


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
	var pose_x := 0
	var pose_queries := 0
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
		pose_queries += 1
		var roots := movement_roots(ids)
		for row: Dictionary in roots:
			row.pose = [1, 0, 0, 1, pose_x, 0]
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


## The target covers the left half of the picture, so a contact can fall beside it.
class HalfReceiver extends Receiver:
	func movement_pick(at: Vector2, handle: String) -> Dictionary:
		return super(at, handle) if at.x < 50 or not handle.is_empty() else {}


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
	late_record()
	idle_records()
	same_record_text()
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
	predicted_drag_at_edge()
	continued_drag(false)
	continued_drag(true)
	await advancing_prediction()
	held_values()
	host_records()
	stored_choices()
	await screen_in_use()
	picture_choices()
	full_and_broken_storage()
	without_a_minor()
	touch_marks()
	picture_points()
	still_picture_lift()
	gestures_after_prediction()
	if failures == 0:
		print("PROFILE_OK ", checks)
	else:
		printerr("Profile checks: %d passed, %d failed" % [checks - failures, failures])
	quit(1 if failures else 0)


# A record whose picture has been replaced renews the grant, unless its target is another item now.
func late_record() -> void:
	var late := Profile.new()
	var picture := Receiver.new()
	root.add_child(late)
	root.add_child(picture)
	late.start(1, JSON.stringify(DEFINITION).to_utf8_buffer())
	late.attach(picture)
	late.access(true)
	picture.applied = true
	picture.movement_applied.emit(7, 1)
	for number: int in [1, 2, 3]:
		late.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": 6 + number,
			"sequence": number, "objects": [TARGET]}))
		check(late.active_ids == [TARGET.instanceId], "record %d is taken one picture late" % number)
		late._start_ms -= 300
		picture.frame += 1
		picture.sequence += 1
		picture.movement_applied.emit(picture.frame, picture.sequence)
	picture.target_generation = 2
	picture.frame += 1
	picture.sequence += 1
	picture.movement_applied.emit(picture.frame, picture.sequence)
	var next: Dictionary = TARGET.duplicate()
	next.generation = int(TARGET.generation) + 1
	late.route(JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": picture.frame - 1,
		"sequence": 4, "objects": [next]}))
	check(late.active_ids.is_empty(), "a late record of the item before is refused")
	late.free()
	picture.free()


func idle_text(number: int, picture_frame: int, cards := [TARGET]) -> String:
	return JSON.stringify({"type": "objects", "viewGeneration": 1, "frame": picture_frame,
		"sequence": number, "objects": cards})


func idle_records() -> void:
	var idle := CountedProfile.new()
	var picture := Receiver.new()
	root.add_child(idle)
	root.add_child(picture)
	idle.start(1, JSON.stringify(DEFINITION).to_utf8_buffer())
	idle.attach(picture)
	idle.access(true)
	picture.applied = true
	idle.route(idle_text(1, 7))
	idle.calls.clear()
	for n: int in range(1, 61):
		idle.clock = n * 17
		if n in [30, 59]:
			# Emulate the one-shot timer firing at its old deadline.
			idle._deadline.stop()
			idle._timeout()
		if n == 20:
			idle.route(JSON.stringify({"type": "choices", "viewGeneration": 1, "revision": 1, "actions": [], "seats": []}))
		idle.route(idle_text(n + 1, picture.frame + 1))
		picture.frame += 1
		picture.sequence += 1
		picture.movement_applied.emit(picture.frame, picture.sequence)
	check(idle.calls.get("profile_same", 0) == 60 and idle.calls.get("profile_route", 0) == 1,
		"sixty rest records avoid full routing")
	check(idle.calls.get("gesture_same", 0) == 120 and idle.calls.get("gesture_sync", 0) == 2,
		"sixty rest pictures use full synchronization only for two deadline timers")
	check(picture.applied_x.size() == 1 and idle.active_ids == [TARGET.instanceId],
		"rest pictures preserve the grant without replacing the table")
	idle.calls.clear()
	idle.route(idle_text(61, picture.frame))
	idle.route(idle_text(62, picture.frame - 1))
	check(idle.calls.get("profile_same", 0) == 2 and idle.calls.get("profile_route", 0) == 0
		and idle.calls.get("gesture_sync", 0) == 0 and idle.calls.get("gesture_same", 0) == 0,
		"repeated sequence or lower frame changes nothing")
	# A same-record ahead of the next picture must retain its ids for a full sync.
	idle.clock += 300
	idle.route(idle_text(62, picture.frame + 1))
	check(idle.pending_ids == [TARGET.instanceId], "same record is pending until its picture")
	picture.pose_x = 1
	picture.frame += 1
	picture.sequence += 1
	idle.calls.clear()
	picture.pose_queries = 0
	picture.movement_applied.emit(picture.frame, picture.sequence)
	check(picture.pose_queries == 1, "changed pose fallback reads the granted poses once")
	check(idle.calls.get("gesture_sync", 0) == 1 and idle.last_sync.nextRoots.size() == 1
		and idle.pending_ids.is_empty(), "changed pose resolves the queued same record in full")
	idle.clock += 200
	idle.sync_picture()
	check(idle.active_ids == [TARGET.instanceId], "queued same record refreshes past the old deadline")
	var changed := TARGET.duplicate(true)
	changed.pose = [1, 0, 0, 1, 1, 0]
	var added := changed.duplicate(true)
	added.handle = "b"
	added.instanceId = "extra"
	var number := 63
	for cards: Array in [[changed], [changed, added], [changed]]:
		idle.calls.clear()
		idle.route(idle_text(number, picture.frame, cards))
		check(idle.calls.get("profile_route", 0) == 1 and idle.calls.get("gesture_sync", 0) == 1,
			"changed, added or removed card routes and synchronizes in full")
		number += 1
	idle.calls.clear()
	var press := InputEventScreenTouch.new()
	press.position = Vector2(120, 110)
	press.pressed = true
	idle.forward(press, FIT, CONTENT, CONTENT.size, 2.0)
	check(idle.calls.get("gesture_sync", 0) == 1 and idle.calls.get("gesture_event", 0) == 1,
		"pointer input synchronizes in full at once")
	idle.cancel("invalidated")
	idle.calls.clear()
	idle.route(idle_text(number, picture.frame, [changed]))
	check(idle.calls.get("profile_route", 0) == 1, "cancel forgets the previous record text")
	# The trailing alias must not keep the fresh grant on the full path.
	idle.calls.clear()
	idle.route(idle_text(number + 1, picture.frame + 1, [changed]))
	picture.frame += 1
	picture.sequence += 1
	picture.movement_applied.emit(picture.frame, picture.sequence)
	check(idle.calls.get("profile_same", 0) == 1 and idle.calls.get("gesture_same", 0) == 2
		and idle.calls.get("profile_route", 0) == 0 and idle.calls.get("gesture_sync", 0) == 0,
		"an idle grant after cancellation recovers both small calls")
	picture.target_generation += 1
	picture.frame += 1
	picture.sequence += 1
	idle.calls.clear()
	picture.movement_applied.emit(picture.frame, picture.sequence)
	check(idle.calls.get("gesture_sync", 0) == 1 and idle.active_ids.is_empty(),
		"changed root generation withdraws the grant in full")
	idle.free()
	picture.free()


func same_record_text() -> void:
	var idle := CountedProfile.new()
	var picture := Receiver.new()
	root.add_child(idle)
	root.add_child(picture)
	idle.start(1, JSON.stringify(DEFINITION).to_utf8_buffer(), false, 1)
	idle.attach(picture)
	idle.access(true)
	picture.applied = true
	var raw := idle_text(10, 7).trim_suffix("}") + ',"future":{"frame":1,"sequence":1,"text":""}}'
	var remaining := 32768 - raw.to_utf8_buffer().size()
	var padded := raw.replace('"text":""', '"text":"' + "é".repeat(remaining >> 1) + "x".repeat(remaining % 2) + '"')
	check(padded.to_utf8_buffer().size() == 32768 and idle.route(padded), "exact UTF-8 size limit routes")
	idle.calls.clear()
	idle.route(padded.replace('"sequence":10', '"sequence":11'))
	check(idle.calls.get("profile_same", 0) == 1 and idle.calls.get("profile_route", 0) == 0,
		"exact UTF-8 size limit permits a same record")
	idle.calls.clear()
	check(not idle.route(padded.replace('"sequence":10', '"sequence":100'))
		and idle.calls.get("profile_same", 0) == 0 and idle.calls.get("profile_route", 0) == 1,
		"counter growth across the UTF-8 limit routes in full")
	idle.route(raw.replace('"sequence":10', '"sequence":12'))
	idle.calls.clear()
	check(not idle.route(raw.replace('"sequence":10', '"sequence":013'))
		and idle.calls.get("profile_same", 0) == 0 and idle.calls.get("profile_route", 0) == 1,
		"leading zero in a top-level JSON integer routes in full")
	idle.route(raw.replace('"sequence":10', '"sequence":13'))
	idle.calls.clear()
	var nested_changed := raw.replace('"frame":1,', '"frame":2,').replace('"sequence":10', '"sequence":14')
	idle.route(nested_changed)
	check(idle.calls.get("profile_same", 0) == 0 and idle.calls.get("profile_route", 0) == 1,
		"changed nested counter is part of the full record text")
	idle.calls.clear()
	check(not idle.route(nested_changed.trim_suffix("}") + ',"sequence":15}')
		and idle.calls.get("profile_same", 0) == 0 and idle.calls.get("profile_route", 0) == 1,
		"duplicate top-level counter is routed in full for refusal")
	idle.free()
	picture.free()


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
	var start: Dictionary = service.call(&"call_value", "session_start", JSON.stringify({
		"offer": JSON.stringify(offer), "installed": ["stream", "movement"], "preference": "B"}))
	check(start.get("selected") == "B", "seat change uses a profile session")
	pending.generation = start.viewGeneration
	service.call(&"call_value", "session_event", JSON.stringify({"viewGeneration": pending.generation,
		"event": {"type": "join", "name": "Guest"}}))
	var messages := []
	pending.closed.connect(func(_reason: String, message: String): messages.append(message))
	pending.seat_selected.connect(func(id: String): messages.append(id))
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
	check(messages == ["02"], "interrupted seat requests only the chosen place")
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


func predicted_drag_at_edge() -> void:
	profile = Profile.new()
	view = Receiver.new()
	root.add_child(profile)
	root.add_child(view)
	view.applied = true
	sent.clear()
	var runner := DelayedRunner.new()
	check(profile.start(1, JSON.stringify(DEFINITION).to_utf8_buffer(), false, 1), "edge prediction profile")
	profile._predictor = runner
	profile.input_requested.connect(_sent)
	check(profile.attach(view, [100, 100]), "edge prediction receiver")
	profile.access(true)
	snapshot(1)
	touch(true)
	drag(18)
	prediction_step()
	runner.complete = true
	profile._drain_prediction()
	check(view.rows[0].drawn[4] == 35.0, "predicted pose before edge move")
	# At x=30, the predicted row maps to -5, while the normal row maps to 21.
	drag(-40)
	check(not profile.capture.is_empty() and sent.size() == 3 and sent.back().kind == "move"
		and sent.back().x == 21.0 and sent.back().y == 62.0, "predicted drag keeps normal mapped point")
	touch(false, 0, false, Vector2(80, 110))
	check(sent.size() == 4 and sent.back().kind == "button" and not sent.back().pressed
		and not sent.back().has("cancelled") and sent.back().x == 50.0 and sent.back().y == 62.0,
		"predicted drag releases only on touch up")
	profile.shutdown()
	profile.free()
	view.free()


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


## A session of layer B up to the seat, before any stream. `minor` 0 is a host
## without one.
func join_session(device := "computer", definition := CHOICES, minor := 1, game := "example",
		preference := "B") -> WireAttempt:
	var attempt := WireAttempt.new()
	attempt.host = Host.new("https://example.com")
	var offer := {"gameId": game, "sessionVersion": 1, "streamVersions": [24],
		"autoSeat": true, "hostLobby": false, "layers": [
			{"layer": "C", "features": [{"id": "stream", "label": "Stream"}],
				"fallback": "Unavailable", "requires": ["stream"]},
			{"layer": "B", "features": [{"id": "movement", "label": "Movement"}],
				"fallback": "Unavailable", "requires": ["movement"], "schema": 1,
				"bytes": 65536, "sha256": "a".repeat(64)}]}
	if minor > 0:
		offer.minor = minor
	var start: Dictionary = attempt.host.core.call(&"call_value", "session_start", JSON.stringify({
		"offer": JSON.stringify(offer), "installed": ["stream", "movement"], "preference": preference}))
	check(start.get("selected") == preference, "joined in the layer asked for")
	attempt.generation = start.viewGeneration
	if preference == "B":
		var active := Profile.new()
		active.device = device
		root.add_child(active)
		check(active.start(start.viewGeneration, JSON.stringify(definition).to_utf8_buffer(), false,
				int(start.get("minor", 0)), start.gameId), "joined with a profile")
		attempt.profile = active
		attempt._had_profile = true
		active.input_requested.connect(attempt._profile_input)
	attempt.event({"type": "join", "name": "Guest"})
	receive(attempt, {"type": "seat", "seatId": "01"})
	return attempt


func receive(attempt: WireAttempt, record: Dictionary) -> void:
	record.viewGeneration = attempt.generation
	var text := JSON.stringify(record)
	if attempt.profile == null or not attempt.profile.route(text):
		attempt.event({"type": "receive", "text": text})


func report(attempt: WireAttempt, values: Dictionary, extra := {}) -> void:
	receive(attempt, {"type": "settings", "values": values}.merged(extra))


func allow(attempt: WireAttempt, allowed := true) -> void:
	receive(attempt, {"type": "access", "allowed": allowed})


func change(attempt: WireAttempt, key: String, value: Variant) -> Dictionary:
	return attempt.profile.change("change", {"patch": {key: value}}, true)


func end(attempt: WireAttempt) -> void:
	if attempt.profile != null:
		attempt.profile.shutdown()
		attempt.profile.free()
		attempt.profile = null
	attempt.host.free()
	attempt.free()


## A change in the panel as the shell makes it: the profile takes it, and what the
## panel would send leaves in a settings event.
func picked(attempt: WireAttempt, key: String, value: Variant) -> void:
	var reply := change(attempt, key, value)
	var out := Kinds.to_send(attempt.profile.definitions.settings, reply.live)
	if not out.is_empty():
		attempt.event({"type": "settings", "values": out})


func forget_choices() -> void:
	DirAccess.remove_absolute(Choices.PATH)


func store(text: String) -> void:
	var file := FileAccess.open(Choices.PATH, FileAccess.WRITE)
	file.store_string(text)
	file.close()


## The queue of its own: only what is held can be replaced, and it is given once.
func held_values() -> void:
	var held := Held.new()
	held.hold({"text": "large", "controls": true})
	held.change({"text": "normal", "quiet": true})
	check(held.take() == {"text": "normal", "controls": true}, "a later change replaces the held value")
	check(held.take().is_empty(), "held values are given once")
	held.change({"text": "large"})
	check(held.take().is_empty(), "a change alone holds nothing")
	check(held.record({"text": "normal"}) == null, "a record without a list has none")
	check(held.record({"text": "normal"}, ["text"]) == ["text"], "a change with nothing to send is done")
	held.hold({"controls": true})
	held.change({"controls": false})
	check(held.record({"controls": true, "speed": 2}, ["controls", "speed"]) == ["speed"],
			"a change that waits to be sent is newer than the record")
	held.drop(["controls"])
	check(held.take().is_empty(), "a held value gives way")
	held.change({"text": "large", "speed": 3})
	held.sent({"text": "large"})
	held.sent({"speed": 3})
	held.record({"text": "large", "speed": 2, "retired": true})
	check(held.record({"speed": 4}, ["speed"]) == [], "a full record answers only the oldest event")
	held.record({"speed": 3})
	check(held.record({"speed": 4}, ["speed"]) == ["speed"], "and the host's word on the later one ends it")
	held.lost()
	held.change({"speed": 3})
	held.sent({"speed": 3})
	held.record({"text": "large", "speed": 2}, null, true)
	check(held.record({"speed": 4}, ["speed"]) == [], "a record that tells everything unasked answers nothing")


func host_records() -> void:
	forget_choices()
	# A record that comes before the stream, and before there is a view.
	var attempt := join_session("phone")
	report(attempt, PLAIN.merged({"speed": 5}, true))
	check(attempt.view == null and attempt.profile.state.saved.speed == 5,
			"a record before the stream is taken: %s" % [attempt.profile.state.saved])
	check(attempt.wishes().is_empty(), "nothing is sent while access is refused")
	check(attempt.profile.change("change", {"patch": {"controls": true}}, false).is_empty()
			and not attempt.profile.state.saved.controls, "a seat edit without access stays refused")
	allow(attempt)
	check(attempt.wishes() == [{"text": "large"}], "the phone default is sent once access is allowed: %s"
			% [attempt.wishes()])
	report(attempt, PLAIN)
	allow(attempt, false)
	allow(attempt)
	check(attempt.wishes().size() == 1 and attempt.profile.state.saved.text == "normal",
			"the default is not offered again, and the host's value stands")
	check(Choices.load_game("example") == null, "neither the host's values nor a default are stored")
	end(attempt)

	attempt = join_session("computer")
	allow(attempt)
	report(attempt, PLAIN)
	check(attempt.wishes().is_empty(), "a computer sends nothing of its own: %s" % [attempt.wishes()])
	end(attempt)

	# A wish is held through refused access, and ends with a fallback to C.
	attempt = join_session("phone")
	report(attempt, PLAIN)
	attempt.event({"type": "settings", "values": {"text": "large"}})
	check(not attempt._done and attempt.wishes().is_empty(), "a refused settings event ends nothing")
	attempt.fallback()
	allow(attempt)
	check(attempt.profile == null and attempt.wishes().is_empty(), "a fallback to C drops what was held")
	receive(attempt, {"type": "settings", "values": PLAIN, "sharedScreen": true})
	check(attempt.shared_screen, "live view hears of the shared screen")
	end(attempt)

	attempt = join_session()
	check(not attempt.shared_screen, "no shared screen before the host says so")
	report(attempt, PLAIN, {"sharedScreen": true})
	report(attempt, PLAIN)
	check(attempt.shared_screen, "a record without the field leaves the shared screen")
	report(attempt, PLAIN, {"sharedScreen": false})
	check(not attempt.shared_screen, "the shared screen goes")
	end(attempt)


func stored_choices() -> void:
	forget_choices()
	var attempt := join_session()
	allow(attempt)
	report(attempt, PLAIN)
	change(attempt, "speed", 4)
	check(Choices.load_game("example") == null, "a host setting is never stored")
	change(attempt, "controls", true)
	change(attempt, "stats", true)
	check(Choices.load_game("example") == {"controls": true, "stats": true},
			"the player's seat and device choices are stored: %s" % [Choices.load_game("example")])
	report(attempt, PLAIN.merged({"text": "large"}, true))
	check(Choices.load_game("example") == {"controls": true, "stats": true}, "the host's value is not stored")
	end(attempt)

	# The stored choice wins over the phone default and is sent once.
	store('[{"game":"example","values":{"text":"normal","controls":true}}]')
	attempt = join_session("phone")
	allow(attempt)
	report(attempt, PLAIN.merged({"text": "large"}, true))
	report(attempt, PLAIN.merged({"text": "large"}, true))
	check(attempt.wishes() == [{"text": "normal", "controls": true}],
			"the stored choice is sent once: %s" % [attempt.wishes()])
	end(attempt)

	# One value unchanged, one unavailable and one for another platform.
	forget_choices()
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN, {"unavailable": ["quiet"]})
	check(not attempt.profile.state.saved.controls, "one value of the preset is already so")
	check(attempt.profile.change("apply_preset", {"id": "all"}, true).get("ok", false), "preset applied")
	var stored: Variant = Choices.load_game("example")
	check(stored == {"text": "large", "controls": false, "stats": true},
			"a preset stores what it sets, also the unchanged: %s" % [stored])
	end(attempt)
	attempt = join_session()
	check(attempt.profile.state.saved.text == "large" and attempt.profile.state.saved.stats
			and not attempt.profile.state.saved.quiet, "a fresh join starts from the choices")
	allow(attempt)
	report(attempt, PLAIN.merged({"controls": true}, true))
	check(attempt.wishes() == [{"text": "large", "controls": false}],
			"and sends what the host has otherwise: %s" % [attempt.wishes()])
	end(attempt)

	forget_choices()
	attempt = join_session("computer", CHOICES, 1, "first")
	allow(attempt)
	change(attempt, "controls", true)
	end(attempt)
	attempt = join_session("computer", CHOICES, 1, "second")
	allow(attempt)
	change(attempt, "quiet", true)
	end(attempt)
	check(Choices.load_game("first") == {"controls": true} and Choices.load_game("second") == {"quiet": true},
			"two games keep apart")
	for index: int in 19:
		Choices.remember("game%d" % index, {"controls": true}, [])
	check(Choices.load_game("first") == null and Choices.load_game("second") != null,
			"past twenty games the least recently changed goes")
	Choices.remember("second", {"quiet": false}, [])
	Choices.remember("another", {"quiet": false}, [])
	check(Choices.load_game("second") != null and Choices.load_game("game0") == null,
			"a change makes a game the most recent")
	var numbers := {"small": 2e-21, "long": 10000000000000.25, "whole": 60.0}
	Choices.remember("numbers", numbers, [])
	check(Choices.load_game("numbers") == numbers, "a number is kept in full: %s" % [Choices.load_game("numbers")])


func screen_in_use() -> void:
	forget_choices()
	store('[{"game":"example","values":{"controls":true,"quiet":false}}]')
	var before := FileAccess.get_file_as_string(Choices.PATH)
	var attempt := join_session("phone")
	report(attempt, PLAIN, {"inUse": true, "sharedScreen": true})
	allow(attempt)
	attempt.view = Host.View.new({} as Dictionary[String, String])
	var panel: Control = PanelScene.instantiate()
	root.add_child(panel)
	attempt.settings_changed.connect(panel.refresh)
	panel.open(attempt)
	await process_frame
	await process_frame
	var fields: Fields = panel.get_node("%ProfileFields")
	var text_row: Fields.Row = fields.get_node("Setting0")
	var normal := text_row.control.get_child(0) as Button
	var controls: Button = fields.get_node("Setting1").control
	var quiet: Button = fields.get_node("Setting2").control
	check(attempt.wishes().is_empty(), "joining a screen in use sends no wishes: %s" % [attempt.wishes()])
	check(normal.button_pressed and not controls.button_pressed and not quiet.button_pressed,
			"the panel shows the settings of the screen in use")
	check(FileAccess.get_file_as_string(Choices.PATH) == before, "joining in use keeps stored choices")
	Prompt.press(quiet)
	check(attempt.wishes() == [{"quiet": true}] and quiet.button_pressed,
			"the panel sends the player's new choice: %s" % [attempt.wishes()])
	check(Choices.load_game("example") == {"controls": true, "quiet": true}, "the panel stores that choice")
	report(attempt, {"quiet": true})
	report(attempt, {"quiet": false})
	check(not quiet.button_pressed and attempt.wishes() == [{"quiet": true}],
			"another device's change is shown without sending anything")
	check(Choices.load_game("example") == {"controls": true, "quiet": true}, "another device's change is not stored")
	panel.close()
	panel.free()
	attempt.view.free()
	end(attempt)
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	check(attempt.wishes() == [{"controls": true, "quiet": true}], "a new join alone sends the stored choices")
	end(attempt)


## What the player chose with a control in the host's picture, as the host's
## record tells it.
func picture_choices() -> void:
	forget_choices()
	var attempt := join_session()
	allow(attempt)
	report(attempt, PLAIN)
	report(attempt, PLAIN.merged({"text": "large", "controls": true}, true), {"chosen": ["text", "controls"]})
	check(attempt.profile.state.saved.text == "large" and attempt.profile.state.saved.controls,
			"the choice in the picture is shown")
	check(attempt.wishes().is_empty(), "nothing is sent for it: %s" % [attempt.wishes()])
	check(Choices.load_game("example") == {"text": "large", "controls": true},
			"and it is stored: %s" % [Choices.load_game("example")])
	end(attempt)
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	check(attempt.wishes() == [{"text": "large", "controls": true}],
			"the next join asks for it: %s" % [attempt.wishes()])
	end(attempt)

	# A wish that waits for access gives way, and the others stay.
	store('[{"game":"example","values":{"text":"large","controls":true}}]')
	attempt = join_session()
	report(attempt, PLAIN)
	report(attempt, {"controls": false}, {"chosen": ["controls"]})
	allow(attempt)
	check(attempt.wishes() == [{"text": "large"}], "the held wish of the key goes: %s" % [attempt.wishes()])
	check(Choices.load_game("example") == {"text": "large", "controls": false},
			"and the choice replaces the stored one: %s" % [Choices.load_game("example")])
	end(attempt)

	store('[{"game":"example","values":{"text":"large","controls":true}}]')
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN, {"chosen": ["text"]})
	check(attempt.wishes() == [{"controls": true}],
			"a choice on the first record beats the stored wish: %s" % [attempt.wishes()])
	check(Choices.load_game("example") == {"text": "normal", "controls": true},
			"and is stored: %s" % [Choices.load_game("example")])
	end(attempt)

	# A stored wish that left and was not answered is no change in the panel.
	store('[{"game":"example","values":{"controls":true}}]')
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	check(attempt.wishes() == [{"controls": true}], "the stored wish leaves")
	report(attempt, {"controls": false}, {"chosen": ["controls"]})
	check(Choices.load_game("example") == {"controls": false}, "a choice takes the place of a sent wish")
	end(attempt)

	# Out of the options, and then unavailable.
	store('[{"game":"example","values":{"text":"large"}}]')
	attempt = join_session()
	report(attempt, {"text": "huge"}, {"chosen": ["text"]})
	check(Choices.load_game("example") == {"text": "large"}, "a value the core refuses is not stored")
	report(attempt, PLAIN, {"unavailable": ["text"], "chosen": ["text"]})
	check(Choices.load_game("example") == {"text": "large"}, "nor one of an unavailable setting")
	report(attempt, PLAIN, {"unavailable": []})
	allow(attempt)
	check(attempt.wishes() == [{"text": "large"}], "and the held wish stands: %s" % [attempt.wishes()])
	end(attempt)

	forget_choices()
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	report(attempt, PLAIN.merged({"stats": true, "speed": 4, "web_only": true, "retired": true}, true),
			{"chosen": ["stats", "speed", "web_only", "retired"]})
	check(not attempt._done and Choices.load_game("example") == null and attempt.wishes().is_empty(),
			"a chosen key of another scope or platform, or an unknown one, is ignored: %s"
			% [Choices.load_game("example")])
	end(attempt)

	# The record was written before the host took either change of the panel.
	forget_choices()
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	picked(attempt, "text", "large")
	picked(attempt, "text", "normal")
	check(attempt.wishes() == [{"text": "large"}, {"text": "normal"}],
			"both changes leave: %s" % [attempt.wishes()])
	var late := {"text": "large", "controls": true}
	report(attempt, late, {"chosen": ["text", "controls"]})
	check(Choices.load_game("example") == {"text": "normal", "controls": true},
			"the newer change in the panel wins: %s" % [Choices.load_game("example")])
	report(attempt, {"text": "large"})
	report(attempt, {"text": "large"}, {"chosen": ["text"]})
	check(Choices.load_game("example").text == "normal", "while an answer is still due")
	report(attempt, {"text": "normal"})
	check(attempt.profile.state.saved.text == "normal"
			and Choices.load_game("example") == {"text": "normal", "controls": true}, "after both answers")
	end(attempt)
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN.merged({"text": "large"}, true))
	check(attempt.wishes() == [{"text": "normal", "controls": true}],
			"the next join has the last value of the panel: %s" % [attempt.wishes()])
	end(attempt)

	forget_choices()
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	picked(attempt, "controls", true)
	report(attempt, {"controls": true})
	report(attempt, {"controls": false}, {"chosen": ["controls"]})
	check(Choices.load_game("example") == {"controls": false},
			"a choice in the picture counts again after the answer: %s" % [Choices.load_game("example")])
	picked(attempt, "controls", true)
	allow(attempt, false)
	allow(attempt)
	report(attempt, {"controls": false}, {"chosen": ["controls"]})
	check(Choices.load_game("example") == {"controls": false}, "no answer is due after a loss of access")
	end(attempt)

	# The change left before the first record.
	store('[{"game":"example","values":{"controls":true}}]')
	attempt = join_session()
	allow(attempt)
	change(attempt, "controls", true)
	report(attempt, PLAIN, {"chosen": ["controls"]})
	check(attempt.wishes() == [{"controls": true}] and Choices.load_game("example") == {"controls": true},
			"a change that is still to be sent beats the first record: %s" % [attempt.wishes()])
	end(attempt)
	# This change was sent, and the host refused it before it first reported the key.
	forget_choices()
	attempt = join_session()
	allow(attempt)
	picked(attempt, "controls", true)
	report(attempt, {"controls": false}, {"unavailable": ["controls"]})
	# That told everything unasked; the answer comes after the next record.
	report(attempt, {"controls": false}, {"chosen": ["controls"]})
	check(Choices.load_game("example") == {"controls": true}, "a full record is no answer")
	report(attempt, {"controls": false})
	report(attempt, {"controls": false}, {"unavailable": [], "chosen": ["controls"]})
	check(Choices.load_game("example") == {"controls": false},
			"a choice after the refusal counts: %s" % [Choices.load_game("example")])
	end(attempt)
	# A refused value is no report: the change still waits in the core.
	store('[{"game":"example","values":{"controls":true}}]')
	attempt = join_session()
	allow(attempt)
	change(attempt, "controls", true)
	report(attempt, {"controls": 42}, {"chosen": ["controls"]})
	report(attempt, PLAIN, {"chosen": ["controls"]})
	check(attempt.wishes() == [{"controls": true}] and Choices.load_game("example") == {"controls": true},
			"nor does a refused value end that: %s" % [attempt.wishes()])
	end(attempt)

	forget_choices()
	DirAccess.make_dir_absolute(Choices.PATH)
	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	report(attempt, PLAIN.merged({"controls": true}, true), {"chosen": ["controls"]})
	check(not attempt._done and attempt.profile.state.saved.controls and attempt.wishes().is_empty(),
			"a choice is shown when it cannot be stored")
	check(Choices.load_game("example") == null, "nothing was stored")
	end(attempt)
	DirAccess.remove_absolute(Choices.PATH)

	attempt = join_session()
	allow(attempt)
	report(attempt, PLAIN)
	attempt.fallback()
	report(attempt, PLAIN.merged({"controls": true}, true), {"chosen": ["controls"]})
	check(not attempt._done and Choices.load_game("example") == null and attempt.wishes().is_empty(),
			"after a fallback to C nothing is stored")
	end(attempt)


func full_and_broken_storage() -> void:
	# A full entry: a known key that was stored first stays, unknown ones go.
	var values := {"controls": true}
	# Stored from the last name down, so that no sorting passes for that order.
	for index: int in range(62, -1, -1):
		values["later%d" % index] = index + 0.5
	store(JSON.stringify([{"game": "example", "values": values}], "", false))
	var attempt := join_session()
	check(attempt.profile.state.saved.controls, "a full entry is read")
	allow(attempt)
	change(attempt, "quiet", true)
	var stored: Variant = Choices.load_game("example")
	check(stored is Dictionary and stored.size() == 64 and stored.get("quiet") == true
			and stored.get("controls") == true and not stored.has("later62") and stored.get("later61") == 61.5,
			"a new choice is kept, the longest stored unknown key goes")
	end(attempt)

	# What the profile does not know may hold anything the format allows.
	store('[{"game":"example","values":{"retired":"\\u000b","tiny":2e-40,"controls":true}}]')
	attempt = join_session()
	check(attempt.profile != null and attempt.profile.state.saved.controls, "odd text and numbers cost nothing")
	end(attempt)

	var many: Array = [{"game": "example", "values": {"controls": true}}]
	for index: int in 20:
		many.append({"game": "game%d" % index, "values": {}})
	for text: String in [JSON.stringify(many), JSON.stringify([many[0], {"game": "example", "values": {"controls": false}}]),
			"", "not json", '{"game":"example"}', '[{"game":"example","values":{"controls":[1]}}]',
			'[{"game":1,"values":{}}]', '[{"game":"example","values":{"controls":true}},null]']:
		store(text)
		attempt = join_session()
		check(Choices.load_game("example") == null and not attempt.profile.state.saved.controls,
				"foreign content is nothing stored: %s" % text)
		allow(attempt)
		change(attempt, "controls", true)
		check(Choices.load_game("example") == {"controls": true}, "and is replaced: %s" % text)
		end(attempt)

	forget_choices()
	DirAccess.make_dir_absolute(Choices.PATH)
	attempt = join_session()
	allow(attempt)
	check(change(attempt, "controls", true).get("ok", false) and attempt.profile.state.saved.controls,
			"a change still acts when it cannot be stored")
	check(Choices.load_game("example") == null, "nothing was stored")
	end(attempt)
	DirAccess.remove_absolute(Choices.PATH)


func without_a_minor() -> void:
	var kept := '[{"game":"example","values":{"stats":true}}]'
	store(kept)
	var data := CHOICES.duplicate(true)
	data.settings = data.settings.filter(func(item: Dictionary) -> bool: return item.key in ["stats", "speed"])
	data.presets = []
	var attempt := join_session("phone", data, 0)
	check(not attempt.profile.state.saved.stats, "without a minor nothing is read")
	report(attempt, {"speed": 5})
	check(attempt.profile.state.saved.speed == 2, "without a minor a record waits for no one")
	allow(attempt)
	report(attempt, {"speed": 5})
	change(attempt, "stats", true)
	change(attempt, "stats", false)
	check(attempt.profile.state.saved.speed == 5 and attempt.wishes().is_empty(),
			"the host's values are taken as before and nothing is sent")
	check(FileAccess.get_file_as_string(Choices.PATH) == kept, "without a minor nothing is written")
	end(attempt)
	forget_choices()


## A drawn stream of `layer`, so that an event takes the shell's own way to the
## wire. By default a 100 pixel square is shown at twice its size with a bar
## of 20 above and below. `gestures` is null for a host that reports none.
func playing(layer: String, gestures: Variant, minor := 1, picture := Vector2i(100, 100)) -> WireAttempt:
	var definition := CHOICES.duplicate(true)
	definition.gestures = {"peek": true, "drag": true, "scroll": false}
	var values := PLAIN
	if minor == 0:
		definition.settings = definition.settings.filter(
				func(item: Dictionary) -> bool: return item.key in ["stats", "speed"])
		definition.presets = []
		values = {"speed": 2}
	var attempt := join_session("computer", definition, minor, "example", layer)
	receive(attempt, {"type": "stream", "descriptor": {"url": "/relay/ws", "resourceBase": "/relay",
		"token": "test", "protocol": 24, "presentation": [picture.x, picture.y]}, "presentationRevision": 5})
	allow(attempt)
	attempt.event({"type": "submitted", "displayedRevision": 5})
	attempt.displayed = true
	report(attempt, values, {} if gestures == null else {"gestures": gestures})
	attempt.view = attempt.host.create_view()
	attempt.view.expected_presentation = picture
	attempt.view._host_content_rect = Rect2(Vector2.ZERO, Vector2(picture))
	attempt._viewport = SubViewport.new()
	attempt._viewport.size = picture
	attempt.image = TextureRect.new()
	attempt.image.size = Vector2(200, 240)
	if attempt.profile != null:
		var receiver := HalfReceiver.new()
		receiver.name = "Picture"
		attempt.profile.add_child(receiver)
		check(attempt.profile.attach(receiver), "the picture supports movement")
		receiver.applied = true
		redraw(attempt)
		check(receiver.rows.size() == 1, "the target is drawn")
	attempt.wire.clear()
	return attempt


## The next host frame with the target in it. A cancelled gesture clears the
## drawn rows until one arrives.
func redraw(attempt: WireAttempt) -> void:
	if attempt.profile == null:
		return
	var receiver: Receiver = attempt.profile.get_node("Picture")
	receiver.frame += 1
	receiver.sequence += 1
	check(attempt.profile.route(JSON.stringify({"type": "objects", "viewGeneration": attempt.generation,
		"frame": receiver.frame, "sequence": receiver.sequence, "objects": [TARGET]})), "the target arrives")
	receiver.movement_applied.emit(receiver.frame, receiver.sequence)


func stop(attempt: WireAttempt) -> void:
	check(not attempt._done, "the session goes on")
	attempt.view.free()
	attempt._viewport.free()
	attempt.image.free()
	end(attempt)


func finger(attempt: WireAttempt, at: Vector2, pressed: bool, canceled := false) -> void:
	var event := InputEventScreenTouch.new()
	event.position = at
	event.pressed = pressed
	event.canceled = canceled
	attempt.forward(event)


func slide(attempt: WireAttempt, at: Vector2, pressure := 0.0) -> void:
	var event := InputEventScreenDrag.new()
	event.position = at
	event.pressure = pressure
	attempt.forward(event)


func click(attempt: WireAttempt, at: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = at
	event.pressed = pressed
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	attempt.forward(event)


func hover(attempt: WireAttempt, at: Vector2, held := true) -> void:
	var event := InputEventMouseMotion.new()
	event.position = at
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if held else 0
	attempt.forward(event)


## What went on the wire since the last call, one line for each action: its kind,
## edge and marks. The host answers each one and draws the next frame.
func marks(attempt: WireAttempt) -> Array:
	attempt._flush_motion()
	var lines := []
	var messages := attempt.sent("input")
	attempt.wire.clear()
	for message: Dictionary in messages:
		var action: Dictionary = message.action
		var words := [action.kind]
		if action.has("pressed"):
			words.append("down" if action.pressed else "up")
		if action.has("pointer"):
			words.append(action.pointer)
		if action.has("cancelled"):
			words.append("cancelled" if action.cancelled else "cancelled false")
		lines.append(" ".join(words))
		receive(attempt, {"type": "result", "requestId": int(message.requestId), "outcome": "ok",
			"hostFrame": 7 if attempt.profile == null else attempt.profile.get_node("Picture").frame})
	if not messages.is_empty():
		redraw(attempt)
	return lines


## The same until the gesture has nothing more to send: it waits for the host's
## answer before it clicks.
func settled(attempt: WireAttempt) -> Array:
	var lines := []
	var got := marks(attempt)
	while not got.is_empty():
		lines.append_array(got)
		got = marks(attempt)
	return lines


func expect(attempt: WireAttempt, lines: Array, label: String) -> void:
	var got := marks(attempt)
	check(got == lines, "%s: %s, not %s" % [label, got, lines])


## The points are on the left half, where the target is, and beside it.
const ON := Vector2(40, 60)
const ON_MOVED := Vector2(80, 60)
const BESIDE := Vector2(140, 160)
const BESIDE_MOVED := Vector2(180, 160)
const BAR := Vector2(140, 5)


## A contact the shell forwards itself: `mark` is what the host is to read of it.
func forwarded(attempt: WireAttempt, mark: String, label: String) -> void:
	var down := ("button down " + mark).strip_edges()
	var up := ("button up " + mark).strip_edges()
	var move := ("move " + mark).strip_edges()
	finger(attempt, BESIDE, true)
	finger(attempt, BESIDE, false)
	expect(attempt, [down, up], label + " tap")
	finger(attempt, BESIDE, true)
	slide(attempt, BESIDE_MOVED)
	expect(attempt, [down, move], label + " drag")
	finger(attempt, BESIDE_MOVED, false)
	expect(attempt, [up], label + " drag release")
	finger(attempt, BESIDE, true)
	slide(attempt, BAR)
	finger(attempt, BAR, false)
	expect(attempt, [down, up], label + " release in the bars")
	for at: Vector2 in [BESIDE, BAR]:
		finger(attempt, BESIDE, true)
		finger(attempt, at, false, true)
		expect(attempt, [down, up], label + " cancelled contact")
	# Blocked by the panel, lost focus and a resize all come this way.
	finger(attempt, BESIDE, true)
	attempt.cancel_input()
	expect(attempt, [down, up], label + " blocked")
	finger(attempt, BESIDE_MOVED, false)
	expect(attempt, [], label + " lift after the balancing release")
	# A screen pen that Godot reports as a touch.
	finger(attempt, BESIDE, true)
	slide(attempt, BESIDE_MOVED, 0.6)
	expect(attempt, [down, move], label + " pen")
	finger(attempt, BESIDE_MOVED, false)
	expect(attempt, [up], label + " pen release")


func mouse_unmarked(attempt: WireAttempt, at: Vector2, to: Vector2, label: String) -> void:
	redraw(attempt)
	var owned := attempt.profile != null and at == ON
	click(attempt, at, true)
	check(attempt.controls.held.is_empty() == owned, label + " mouse takes its own way")
	var lines := settled(attempt)
	hover(attempt, to)
	lines.append_array(settled(attempt))
	click(attempt, to, false)
	lines.append_array(settled(attempt))
	check("button down" in lines and "button up" in lines
			and lines.all(func(line: String) -> bool: return line in ["move", "button down", "button up"]),
			"%s mouse is not marked: %s" % [label, lines])
	redraw(attempt)
	click(attempt, at, true)
	lines = settled(attempt)
	attempt.cancel_input()
	lines.append_array(settled(attempt))
	check(lines.all(func(line: String) -> bool: return line in ["move", "button down", "button up"]),
			"%s blocked mouse is not marked: %s" % [label, lines])


## A contact the profile owns: the core's gesture makes the actions.
func owned_contact(attempt: WireAttempt, mark: String, cancelled: String, label: String,
		one_tap := false) -> void:
	var down := ("button down " + mark).strip_edges()
	var up := ("button up " + mark).strip_edges()
	var move := ("move " + mark).strip_edges()
	var cut := (up + " " + cancelled).strip_edges()
	redraw(attempt)
	finger(attempt, ON, true)
	check(attempt.controls.held.is_empty(), label + " contact belongs to the profile")
	expect(attempt, [], label + " press waits for the gesture")
	finger(attempt, ON, false)
	var lines := settled(attempt)
	var first := [move, down, up] if one_tap else [move]
	check(lines == first, "%s first tap, one tap acts %s: %s" % [label, one_tap, lines])
	# Past the debounce, the second tap on the same target clicks it.
	attempt.profile._start_ms -= 300
	redraw(attempt)
	finger(attempt, ON, true)
	finger(attempt, ON, false)
	lines = settled(attempt)
	check(down in lines and up in lines and lines.all(func(line: String) -> bool: return line in [move, down, up]),
			"%s second tap clicks: %s" % [label, lines])
	for ending: String in ["up", "cancelled contact", "blocked"]:
		redraw(attempt)
		finger(attempt, ON, true)
		slide(attempt, ON_MOVED, 0.6 if ending == "up" else 0.0)
		lines = settled(attempt)
		check(down in lines and lines.all(func(line: String) -> bool: return line in [move, down]),
				"%s drag before %s: %s" % [label, ending, lines])
		if ending == "blocked":
			attempt.cancel_input()
		else:
			finger(attempt, ON_MOVED, false, ending != "up")
		lines = settled(attempt)
		var release := up if ending == "up" else cut
		check(lines.count(release) == 1 and lines.all(func(line: String) -> bool: return line in [move, release]),
				"%s drag %s: %s" % [label, ending, lines])


func points(attempt: WireAttempt) -> Array:
	attempt._flush_motion()
	var result := []
	for message: Dictionary in attempt.sent("input"):
		var action: Dictionary = message.action
		var kind: String = action.kind
		if kind == "button":
			kind = "down" if action.pressed else "up"
		result.append([kind, Vector2(action.x, action.y)])
	marks(attempt)
	return result


## Display the picture at half size between two 60 pixel bars. The host
## fits it separately into its own window, which can have different bars.
func picture_points() -> void:
	for window: Vector2 in [Vector2(1920, 1080), Vector2(2560, 1440), Vector2(1280, 720)]:
		for width: int in [1920, 2340, 2520]:
			var picture := Vector2i(width, 1080)
			var content := Vector2(picture) * window.x / width
			for layer: String in ["C", "B"]:
				var label := "%s window %s picture %s" % [layer, window, picture]
				var attempt := playing(layer, null, 1, picture)
				attempt.view._host_content_rect = Rect2((window - content) / 2, content)
				attempt.image.size = Vector2(width * 0.5, 660)
				var at := Vector2(310, 220)
				var tap := Vector2(620, 320)
				var last := Vector2(820, 440)
				finger(attempt, at, true)
				finger(attempt, at, false)
				check(points(attempt) == [["down", tap], ["up", tap]], label + " tap")
				var wheel := InputEventMouseButton.new()
				wheel.button_index = MOUSE_BUTTON_WHEEL_UP
				wheel.pressed = true
				wheel.position = at
				attempt.forward(wheel)
				check(points(attempt) == [["wheel", tap]], label + " wheel")
				hover(attempt, at, false)
				check(points(attempt) == [["move", tap]], label + " mouse move")
				finger(attempt, at, true)
				slide(attempt, Vector2(410, 280))
				finger(attempt, Vector2(410, 30), false)
				check(points(attempt) == [["down", tap], ["move", last], ["up", last]],
					label + " release in a bar uses the last point")
				if layer == "B":
					# HalfReceiver stands in for a movement pick in picture pixels.
					click(attempt, Vector2(23, 75), true)
					check(attempt.controls.held.is_empty(), label + " profile owns the card")
					check(points(attempt) == [["down", Vector2(46, 30)]], label + " card press")
					click(attempt, Vector2(23, 75), false)
					settled(attempt)
				stop(attempt)


	# The receiver crops the host's 50-pixel bars and floors the backing size.
	# TextureRect fits the resulting 500 x 300 texture, while input uses the
	# original 1001 x 601 content pixels.
	for layer: String in ["C", "B"]:
		var attempt := playing(layer, null, 1, Vector2i(1001, 701))
		attempt.view._host_content_rect = Rect2(0, 50, 1001, 601)
		attempt.view.backing_scale = 0.5
		attempt._viewport.size_2d_override = Vector2i(1001, 601)
		attempt._viewport.size_2d_override_stretch = true
		attempt._viewport.size = Vector2i(500, 300)
		attempt.image.size = Vector2(3000, 2100)
		var at := Vector2(1500, 600)
		var target := Vector2(500.5, 150.25)
		finger(attempt, at, true)
		finger(attempt, at, false)
		check(points(attempt) == [["down", target], ["up", target]], layer + " scaled tap in content pixels")
		if layer == "B":
			click(attempt, Vector2(120, 240), true)
			check(attempt.controls.held.is_empty(), "scaled profile owns the card")
			var sent := points(attempt)
			check(sent.size() == 1 and sent[0][0] == "down"
				and (sent[0][1] as Vector2).is_equal_approx(Vector2(40.04, 30.05)),
				"scaled profile press is mapped in content pixels: %s" % [sent])
			click(attempt, Vector2(120, 240), false)
			settled(attempt)
		stop(attempt)


func touch_marks() -> void:
	forget_choices()
	var gestures := {"oneTapActs": true, "releaseClearsFocus": false, "peekLift": 24, "dragLift": 48,
		"returnsCanceled": true}
	var keeps := gestures.merged({"returnsCanceled": false}, true)
	for layer: String in ["C", "B"]:
		var attempt := playing(layer, gestures)
		forwarded(attempt, "touch", layer)
		mouse_unmarked(attempt, BESIDE, BESIDE_MOVED, layer + " beside")
		mouse_unmarked(attempt, ON, ON_MOVED, layer + " over the target")
		if layer == "B":
			owned_contact(attempt, "touchGesture", "cancelled", "B owned", true)
		stop(attempt)
		# A host that reports no gestures, and one from before the minor, get the
		# same actions without the fields.
		for minor: int in [1, 0]:
			attempt = playing(layer, null, minor)
			forwarded(attempt, "", "%s without gestures, minor %d" % [layer, minor])
			if layer == "B":
				owned_contact(attempt, "", "", "B owned without gestures, minor %d" % minor)
			stop(attempt)
	var attempt := playing("B", keeps)
	owned_contact(attempt, "touchGesture", "", "B owned on a host that keeps a cancelled drag", true)
	stop(attempt)
	attempt = playing("B", gestures.merged({"oneTapActs": false}, true))
	owned_contact(attempt, "touchGesture", "cancelled", "B owned on a host that focuses first")
	stop(attempt)
	# A fallback from B to C keeps the marks of the shell's own actions.
	attempt = playing("B", gestures)
	finger(attempt, BESIDE, true)
	attempt.fallback()
	expect(attempt, ["button down touch", "button up touch"], "a held touch at a fallback")
	stop(attempt)
	forget_choices()


## The record passes through the attempt, and nothing else happens after it.
func still_picture_lift() -> void:
	forget_choices()
	var gestures := {"oneTapActs": true, "releaseClearsFocus": false, "peekLift": 24, "dragLift": 48,
		"returnsCanceled": true}
	var attempt := playing("B", gestures)
	var receiver: Receiver = attempt.profile.get_node("Picture")
	finger(attempt, ON, true)
	attempt.profile._start_ms -= 100
	attempt.profile._timeout()
	check(receiver.rows[0].drawn[5] == -24, "a peek is drawn at the host's lift: %s" % [receiver.rows[0].drawn])
	for lift: int in [40, 0]:
		report(attempt, PLAIN, {"gestures": gestures.merged({"peekLift": lift}, true)})
		check(receiver.rows[0].drawn[5] == -lift,
				"a still picture shows the new lift %d: %s" % [lift, receiver.rows[0].drawn])
	finger(attempt, ON, false)
	stop(attempt)
	forget_choices()


## A fallback from A to B keeps the profile handle, and so the host's gestures.
func gestures_after_prediction() -> void:
	profile = Profile.new()
	view = Receiver.new()
	root.add_child(profile)
	root.add_child(view)
	view.applied = true
	sent.clear()
	check(profile.start(1, JSON.stringify(DEFINITION).to_utf8_buffer(), false, 1), "prediction profile")
	profile._predictor = DelayedRunner.new()
	profile.input_requested.connect(_sent)
	# The record comes before there is a view.
	profile.host_settings({}, null, {"oneTapActs": true, "releaseClearsFocus": false, "peekLift": 24,
		"dragLift": 48, "returnsCanceled": true})
	check(profile.attach(view, [100, 100]), "prediction receiver")
	profile.access(true)
	profile.stop_prediction()
	snapshot(1)
	view.movement_applied.emit(7, 1)
	touch(true)
	touch(false)
	check(sent.map(func(action: Dictionary) -> String: return action.kind) == ["move", "button", "button"],
			"one tap acts after prediction stops: %s" % [sent])
	profile.shutdown()
	profile.free()
	view.free()
