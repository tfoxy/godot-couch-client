extends SceneTree
## Exercise the installed shell and renderer through their normal input path.

const Entry = preload("res://shell/session/entry.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")
## The value the check gives each setting, away from the profile's default.
const CHANGES := {"refresh_rate": 30, "stream_freeze_spines": true}
# What the run expects of its host. Both come from the runner, never from the
# offer, so a client or host that disagrees fails the check.
var expect_minor := OS.get_environment("SESSION_EXPECT_MINOR")
var expect_scope := OS.get_environment("SESSION_EXPECT_SCOPE")
var entry: Entry
var folder: String
var failed := false
var submissions := 0
var prediction := OS.get_environment("SESSION_PREDICTION") == "1"
var results: Array[Dictionary] = []


class DelayedHost extends "res://shell/session/host.gd":
	signal resume_download

	func artifact(kind: String, _spec: Dictionary, _minor := 0) -> Dictionary:
		if kind == "profile":
			return {"bytes": JSON.stringify({"schema": 1, "settings": [], "presets": [], "actions": [],
				"seats": [], "gestures": {"drag": true, "peek": true, "scroll": true}}).to_utf8_buffer()}
		await resume_download
		return {"error": "cancelled"}


## Passes every call to the host's core and keeps the records exchanged.
class Recorder extends RefCounted:
	var sent: Array[Dictionary] = []
	var replies: Array[Dictionary] = []
	var _core: RefCounted

	func _init(core: RefCounted) -> void:
		_core = core

	func call_value(method: String, input: String) -> Dictionary:
		return call(method, input)

	func session_start(input: String) -> Dictionary:
		return _core.call(&"call_value", "session_start", input)

	func session_event(input: String) -> Dictionary:
		var request: Dictionary = JSON.parse_string(input)
		if request.event.type == "receive":
			var record: Variant = JSON.parse_string(request.event.text)
			if record is Dictionary and record.get("type") == "settings":
				replies.append(record)
		var reply: Dictionary = _core.call(&"call_value", "session_event", input)
		for effect: Dictionary in reply.get("effects", []):
			if effect.type == "send":
				sent.append(effect.message)
		return reply


class RecordingHost extends "res://shell/session/host.gd":
	var asked: Array[String] = []

	func _read(kind: String, limit: int, query := "") -> Dictionary:
		asked.append(kind + query)
		return await super._read(kind, limit, query)


## Takes over from the host that fetched the offer, with the same session.
func record_host() -> RecordingHost:
	var old := entry._host
	var host := RecordingHost.new(old.origin)
	host.core = Recorder.new(old.core)
	entry.add_child(host)
	entry._host = host
	old.queue_free()
	return host


func check_join(records: Array[Dictionary]) -> void:
	var joins := records.filter(func(record: Dictionary) -> bool: return record.type == "join")
	var minor := expect_minor.to_int()
	check(joins.size() == 1 and joins[0].has("minor") == (minor > 0) and joins[0].get("minor", 0) == minor,
		"join with minor %d: %s" % [minor, joins])


func check_scopes(settings: Array) -> void:
	var scopes := {}
	for item: Dictionary in settings:
		if CHANGES.has(item.key):
			scopes[item.key] = item.get("scope", "device")
	check(scopes.size() == CHANGES.size() and scopes.values().all(
		func(scope: String) -> bool: return scope == expect_scope), "%s scope: %s" % [expect_scope, scopes])


func only(values: Dictionary, key: String) -> bool:
	return values.keys() == [key] and values[key] == CHANGES[key]


## Changes one setting with its row's control. Only a change that reaches every
## seat is asked about.
func change(panel: Node, profile: Node, recorder: Recorder, key: String) -> void:
	var settings := func(record: Dictionary) -> bool: return record.type == "settings"
	var sent_before := recorder.sent.filter(settings).size()
	var replies_before := recorder.replies.size()
	var found: Dictionary = panel.get_node("%ProfileFields").get("_settings")[key]
	var definition: Dictionary = found.definition
	if definition.type == "bool":
		(found.row.control as Button).button_pressed = CHANGES[key]
	else:
		var slider := found.row.control.get_node("Slider") as HSlider
		slider.value = roundf((CHANGES[key] - definition.min) / definition.step)
		found.row.commit()
	var asked: bool = panel.confirmation.visible
	check(asked == (expect_scope == "host"), key + " question")
	if asked:
		panel.confirmation.get_ok_button().pressed.emit()
	var records := recorder.sent.filter(settings).slice(sent_before)
	check(records.size() == 1 and only(records[0].values, key), "%s record: %s" % [key, records])
	for frame in 300:
		if recorder.replies.size() > replies_before:
			break
		await process_frame
	var replies := recorder.replies.slice(replies_before)
	check(replies.size() == 1 and only(replies[0].values, key), "%s reply: %s" % [key, replies])
	check(profile.state.saved[key] == CHANGES[key], key + " saved after the reply")


func cancel_download() -> void:
	var waiting: Entry = load("res://shell.tscn").instantiate()
	# A port of its own, so that no host on the network is heard.
	waiting.announcements.port = 0
	root.add_child(waiting)
	waiting._host = DelayedHost.new("https://localhost")
	waiting.add_child(waiting._host)
	waiting._offer = {"selected": "A", "viewGeneration": 1, "available": [{}, {}, {}]}
	waiting._choose("A")
	var pending := waiting._profile
	check(is_instance_valid(pending), "profile held while fetching prediction")
	waiting.return_to_hosts("")
	check(not is_instance_valid(pending), "cancellation releases the pending profile")
	waiting.free()


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if not value:
		failed = true
		printerr("FAIL ", label)


func shot(label: String) -> Image:
	await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check("%dx%d" % [image.get_width(), image.get_height()] == folder.get_file(), label + " size")
	check(image.save_png(folder.path_join(label + ".png")) == OK, label + " screenshot")
	return image


func green(image: Image, x: int, y: int) -> bool:
	var size := Vector2(image.get_size())
	var scale := minf(size.x / 1920.0, size.y / 1080.0)
	var point := Vector2i(size / 2 + Vector2(x - 960, y - 540) * scale)
	var color := image.get_pixelv(point)
	return color.g > 0.8 and color.r < 0.2 and color.b < 0.2


func touch(at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.position = at
	event.pressed = pressed
	root.push_input(event, true)


func drag_completed(profile: Node) -> bool:
	# The call can start and finish between two process_frame signals. During
	# completion validation the profile still has the input being checked.
	var drag_call: Array[int] = []
	var observe := func() -> void:
		if profile._predictor == null or not profile._predictor.busy or not drag_call.is_empty():
			return
		var job: Array = profile._predictor._pending
		for entry: Dictionary in job:
			var bytes := String(entry.input).hex_decode()
			var offset := 64 + bytes.decode_u32(40) * 112
			for i in bytes.decode_u32(44):
				if bytes.decode_u32(offset + i * 48 + 8) == 4:
					drag_call.append(String(job.back().input).left(32).hex_decode().decode_u32(12))
					return
	profile.updated.connect(observe)
	var completed := false
	for frame in 16:
		await process_frame
		if not is_instance_valid(profile):
			return false
		if profile._predictor == null or profile._predictor.failed:
			break
		if drag_call.is_empty():
			continue
		var pending: Array = profile._predictor._pending
		if pending.is_empty():
			completed = true
			break
		var bytes: PackedByteArray = String(pending.back().input).hex_decode()
		if bytes.decode_u32(12) != drag_call[0]:
			completed = true
			break
	profile.updated.disconnect(observe)
	return completed


func run() -> void:
	if expect_minor.is_empty():
		expect_minor = "1"
	if expect_scope.is_empty():
		expect_scope = "seat"
	if expect_minor not in ["0", "1"] or expect_scope not in ["host", "seat"]:
		printerr("FAIL SESSION_EXPECT_MINOR is 0 or 1 and SESSION_EXPECT_SCOPE host or seat")
		quit(1)
		return
	if prediction:
		cancel_download()
	var args := OS.get_cmdline_user_args()
	folder = args[1]
	var address := args[0]
	var local := address.begins_with("http://")
	Saved.new(true).remember(args[0], "Movement fixture")
	entry = load("res://shell.tscn").instantiate()
	# A port of its own, so that no host on the network is heard.
	entry.announcements.port = 0
	root.add_child(entry)
	entry.session_ready.connect(func(_host: Node, _offer: Dictionary) -> void:
		check(_offer.selected == ("A" if prediction else "B"), "joined the chosen layer")
		if prediction:
			check(_offer.selected == "A" and _offer.available[2].sha256 == OS.get_environment("SESSION_PREDICTOR_DIGEST"),
				"matched the predictor used for replay")
		entry._attempt.receipt_sent.connect(func() -> void: submissions += 1)
		entry._attempt.action_result.connect(func(result: Dictionary) -> void: results.append(result))
		entry._attempt.closed.connect(func(reason: String, message: String) -> void:
			print("closed ", reason, " ", message)))
	if folder.get_file() != "1280x720":
		entry._hosts.mobile_controls = true
		entry._hosts.present("")
	# An empty first list would immediately join with a saved name.
	entry._hosts.settings.session_name = ""
	entry._hosts.settings.auto_join = false
	entry._hosts.settings.local_prediction = prediction
	entry._hosts.refresh_settings()
	entry._hosts._saved.get_child(-1).get_child(0).pressed.emit()
	var player := entry._selection.player
	await player.focus_entered
	check(entry._selection.visible and player.has_focus(), "name form offered with name field focused")
	player.text = "Alex"
	player.text_changed.emit(player.text)
	var join := entry._selection.get_node("%Join") as Button
	check(join.is_visible_in_tree() and not join.disabled, "Join enabled with a filled name")
	if local:
		check(entry._host.origin == address and entry._offer.selected == "B", "local profile offer")
		check(entry._selection.get_node("%LocalWarning").visible, "local warning without A")
	elif prediction or OS.get_environment("SESSION_REQUIRE_PREDICTION") == "1":
		check(entry._offer.available.size() == 3, "unforced A must be offered")
	await shot("offer")
	# Keep the original host alive until the selection has fetched its list.
	var host := record_host()
	var recorder := host.core as Recorder
	if prediction:
		join.grab_focus()
		check(join.has_focus(), "Join focused for ui_accept")
		var accept := InputEventAction.new()
		accept.action = &"ui_accept"
		accept.pressed = true
		root.push_input(accept)
		accept.pressed = false
		root.push_input(accept)
	else:
		if local:
			print("MOVEMENT_BEFORE_JOIN")
			check(OS.read_string_from_stdin() == "J", "host checked before Join")
		join.pressed.emit()
	await entry.session_ready
	var attempt := entry._attempt
	await attempt.submitted
	check_join(recorder.sent)
	var profile_path := "profile?minor=1" if expect_minor == "1" else "profile"
	var asked: Array[String] = [profile_path]
	if prediction:
		asked.append("predictor")
	check(host.asked == asked, "requests %s: %s" % [asked, host.asked])
	if local:
		var live := attempt.view.live_client()
		var socket := address.replace("http://", "ws://")
		check(attempt._peer.get_requested_url() == socket + "/client/session/control", "local control socket")
		check(live.origin == address and live.resource_base.begins_with(address + "/render-stream/"),
			"local resource origin")
		check(live.peer.get_requested_url() == socket + live.resource_base.trim_prefix(address) + "/ws",
			"local stream socket")
	var profile := attempt.profile
	if profile == null:
		printerr("FAIL missing profile")
		quit(1)
		return
	while profile.active_ids.is_empty():
		await profile.updated
	check(profile.active_ids.size() == 1, "one resolved target")
	check_scopes(profile.definitions.settings)
	var picture: Dictionary = attempt.view.movement_picture()
	check(picture.get("sequence") == 1, "initial picture")
	check(not entry._panel.visible and not attempt.view._report_frame.is_valid(), "metrics initially off")
	var still := await shot("play")
	check(green(still, 960, 600) and not green(still, 960, 360), "host pose")

	var center := attempt.image.size / 2
	touch(center, true)
	await create_timer(0.22).timeout
	var peek := await shot("peek")
	check(green(peek, 960, 360) and not green(peek, 960, 600), "peek without another picture")
	touch(center, false)
	check(profile.capture.is_empty(), "peek released")
	await process_frame

	touch(center, true)
	var drag := InputEventScreenDrag.new()
	drag.relative = Vector2(480 * minf(attempt.image.size.x / 1920.0, attempt.image.size.y / 1080.0), 0)
	drag.position = center + drag.relative
	root.push_input(drag, true)
	if prediction:
		check(await drag_completed(profile), "prediction worker completed the drag start")
		profile._prediction_failed()
		check(entry._preference == "B" and not profile.capture.is_empty(), "fallback continues the drag")
	var moved := await shot("drag")
	check(green(moved, 1440, 420) and not green(moved, 960, 480), "drag redraw")
	var hit: Dictionary = attempt.view.movement_pick(Vector2(1440, 420))
	check(hit.get("handle") == "target" and absf(hit.mapped[0] - 960) < 4 and absf(hit.mapped[1] - 540) < 4,
		"drawn center picks same target at original coordinates")
	touch(drag.position, false)
	var released := await shot("release")
	check(green(released, 960, 600) and not green(released, 1440, 420), "release returns host pose")
	check(profile.capture.is_empty() and attempt.view.movement_picture() == picture, "unchanged applied picture")
	check(not attempt.view._report_frame.is_valid(), "gestures without metrics")
	while attempt._pending > 0:
		await attempt.action_result
	check(results.size() >= 3 and results.all(func(r: Dictionary) -> bool: return r.outcome == "ok"),
		"ordered input outcomes")
	var before := results.size()
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(entry._panel.visible and attempt.view._report_frame.is_valid(), "settings open")
	var panel := entry._panel
	var fields := panel.get_node("%ProfileFields")
	check("controls" in fields.pages() and "sound" in fields.pages() and "session" in fields.pages(),
		"session and device settings are reachable")
	var wide := root.size.x > root.size.y
	check(panel.get_node("%Rail").visible == wide
		and panel.get_node("%NavScroll").get_parent() == panel.get_node("%Rail" if wide else "%Main"),
		"rail on a wide screen, tabs on a tall one")
	panel.show_page("sound")
	var rows: Array = fields.page_rows()
	check(rows.size() == 2 and rows[0].title.text == "Sound" and rows[1].title.text == "Sound volume"
		and not panel.get_node("%Leave").is_visible_in_tree(), "sound page without Leave")
	panel.show_page("controls")
	await shot("settings")
	var scroll := panel.get_node("%ProfileScroll") as ScrollContainer
	var last: Control = fields.page_rows()[-1]
	scroll.ensure_control_visible(last)
	await process_frame
	check(scroll.get_global_rect().grow(panel.get_node("SafeArea").scale.y + 1).encloses(last.get_global_rect()),
		"the last row scrolls into view")
	await shot("settings-scrolled")
	for key: String in CHANGES:
		panel.show_page(fields.get("_settings")[key].row.group)
		await change(panel, profile, recorder, key)
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not entry._panel.visible and not attempt.view._report_frame.is_valid(), "settings close stops metrics")
	check(before == results.size() and attempt._pending == 0, "settings sent no input")
	check(submissions == 1, "redraw did not submit a new picture")
	entry._leave()
	await create_timer(0.3).timeout
	if not failed:
		print("MOVEMENT_OK")
	quit(1 if failed else 0)
