extends SceneTree

const Entry = preload("res://shell/session/entry.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")
const Controls = preload("res://shell/session/controls.gd")
const WebTransport = preload("res://shell/session/web_transport.gd")

var entry: Entry
var passed := 0
var failed := false
var folder: String
var size_label: String
var address: String
var results := []
var receipts := []
var expected_status := "You left the session."
## "wt" or "wt-closed" for a run against a host that offers WebTransport, else "".
var carrier := ""
var udp_port := 0
var opened_at := 0
var settled_after := -1
signal playing
signal submissions_drained


# Exercise the real receiver's submitted-ACK interception and the real attempt
# with a stand-in capture connection. Keep outgoing control records in memory.
class IdentityClient extends RsLiveClient:
	func connect_descriptor(_descriptor: Dictionary) -> Error:
		return OK

	func send_ack(_id: String, _seq: int, _stage: String, _time: int) -> Error:
		return OK


class IdentityView extends "res://shell/render_stream/render_stream_view.gd":
	func _init(args: Dictionary[String, String]) -> void:
		super(args)
		_client = IdentityClient.new()

	func _ready() -> void:
		pass

	func _process(_delta: float) -> void:
		pass

	func _exit_tree() -> void:
		pass

	func announce(id: String) -> void:
		_report.session_id = "same-capture"
		_stream_id = id

	func acknowledge(stage: String, sequence: int) -> void:
		_send(RsLiveClient.ack(_stream_id, sequence, stage, Time.get_ticks_usec()))


class IdentityHost extends "res://shell/session/host.gd":
	func create_view(_connect_timeout_ms := 0) -> View:
		var options: Dictionary[String, String] = {}
		return IdentityView.new(options)


class IdentityAttempt extends "res://shell/session/attempt.gd":
	var wire: Array[Dictionary] = []

	func _process(_delta: float) -> void:
		pass

	func _send(message: Dictionary) -> Error:
		wire.append(message)
		return OK

	func receive(record: Dictionary) -> void:
		record.viewGeneration = generation
		event({"type": "receive", "text": JSON.stringify(record)})

	func first_frames() -> Array[Dictionary]:
		return wire.filter(func(message: Dictionary) -> bool: return message.type == "firstFrame")


## The attempt handles stream_submitted with CONNECT_DEFERRED. A process
## frame can begin before the queue drains after frame_post_draw.
func drain_submissions() -> void:
	submissions_drained.emit.call_deferred()
	await submissions_drained


func identity() -> void:
	# The standalone host offers only C; explicitly negotiate B on this isolated
	# attempt and use the same revision and viewport for both streams.
	var listener := TCPServer.new()
	check(listener.listen(0, "127.0.0.1") == OK, "identity control listener")
	var host := IdentityHost.new("http://127.0.0.1:%d" % listener.get_local_port())
	var advertised := {"gameId": "fixture", "sessionVersion": 1, "streamVersions": [24],
		"autoSeat": true, "hostLobby": false, "layers": [
			{"layer": "C", "features": [{"id": "stream", "label": "Live view"}],
				"fallback": "Required", "requires": ["stream"]},
			{"layer": "B", "features": [{"id": "movement", "label": "Movement"},
				{"id": "streamIdentity", "label": "Extra controls on a shared screen"}],
				"fallback": "Live view only", "requires": ["movement"],
				"schema": 1, "bytes": 1, "sha256": "a".repeat(64)}]}
	var offer: Dictionary = host.core.call(&"call_value", "session_start", JSON.stringify({
		"offer": JSON.stringify(advertised), "installed": ["stream", "movement", "streamIdentity"],
		"preference": "B"}))
	check(offer.get("streamIdentity", false) and offer.selected == "B", "identity negotiated B")
	var attempt := IdentityAttempt.new()
	root.add_child(attempt)
	attempt.start(host, offer, "Alex")
	attempt.event({"type": "join", "name": "Alex"})
	check(attempt.wire[0].layer == "B" and attempt.wire[0].get("streamIdentity", false), "identity B join")
	attempt.receive({"type": "attempt", "attemptId": "first"})
	attempt.receive({"type": "seat", "seatId": "one"})
	var base := "/render-stream/" + "a".repeat(32)
	attempt.receive({"type": "stream", "presentationRevision": 7, "descriptor": {
		"protocol": 24, "url": base + "/ws", "resourceBase": base,
		"token": "fixture", "presentation": [1280, 720], "inputEcho": false}})
	var view := attempt.view as IdentityView
	check(view != null and view._echo_run == 0, "identity receiver without echo")
	var pack_first_frames: Array[bool] = []
	view.first_frame.connect(func() -> void: pack_first_frames.append(true))
	var first := "a".repeat(32)
	var second := "b".repeat(32)
	view.announce(first)
	view.acknowledge("applied", 1)
	await drain_submissions()
	check(attempt.first_frames().is_empty() and not attempt.displayed, "announcement and apply do not receipt")
	await RenderingServer.frame_post_draw
	view.acknowledge("submitted", 1)
	await drain_submissions()
	var expected := [{"type": "firstFrame", "viewGeneration": offer.viewGeneration,
		"attemptId": "first", "streamId": first}]
	check(attempt.first_frames() == expected and attempt.displayed, "first drawn stream ID")
	if attempt._done:
		attempt.free()
		host.free()
		listener.stop()
		return
	view.acknowledge("submitted", 2)
	view.announce(second)
	view.acknowledge("applied", 1)
	await drain_submissions()
	check(attempt.first_frames() == expected, "second announcement does not receipt")
	await RenderingServer.frame_post_draw
	view.acknowledge("submitted", 1)
	view.acknowledge("submitted", 2)
	view.announce("c".repeat(32))
	await drain_submissions()
	expected.append({"type": "firstFrame", "viewGeneration": offer.viewGeneration,
		"attemptId": "first", "streamId": second})
	check(attempt.first_frames() == expected and attempt.revision == 7
		and attempt._viewport.size == Vector2i(1280, 720), "second drawn stream ID in the same attempt")
	check(pack_first_frames.size() == 1, "pack first_frame listener called once without arguments")
	attempt.event({"type": "fallback", "layer": "C"})
	view.acknowledge("submitted", 1)
	await drain_submissions()
	check(not attempt._done and attempt.first_frames() == expected, "identity omitted after fallback")
	attempt.event({"type": "leave"})
	attempt.free()
	host.free()
	listener.stop()


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if not ok:
		print("FAIL ", label)
		failed = true
		quit(1)
		return
	passed += 1
	print("pass ", label)


func shot(label: String) -> void:
	await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check(str(image.get_width()) + "x" + str(image.get_height()) == size_label, label + " size")
	if label == "play" and size_label != "1280x720":
		check(image.get_pixel(1, 1) == Color.BLACK and image.get_pixel(image.get_width() / 2, image.get_height() / 2) != Color.BLACK, "black bars outside stream")
	check(image.save_png(folder.path_join(label + ".png")) == OK, label + " screenshot")


func key(code: Key, pressed := true, shortcut := false, echo := false) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = pressed
	event.echo = echo
	event.shift_pressed = shortcut
	event.alt_pressed = shortcut
	event.ctrl_pressed = shortcut
	root.push_input(event, true)


func shortcut(code: Key) -> void:
	key(code, true, true)
	key(code, true, true, true)
	key(code, false)


func confirm_local() -> void:
	if not address.begins_with("http://"):
		return
	var selection := entry._selection
	await selection.player.focus_entered
	selection.player.text = "Alex"
	selection.player.text_changed.emit(selection.player.text)
	await process_frame
	var join := selection.get_node("%Join") as Button
	check(selection.visible and join.is_visible_in_tree() and not join.disabled, "explicit local Join")
	check(selection.get_node("%LocalWarning").visible, "unencrypted warning")
	check(entry._offer.selected == "C", "live view only")
	print("fixture before_join")
	check(OS.read_string_from_stdin() == "J", "host checked before Join")
	join.pressed.emit()


func check_refusal(mode: Window.Mode) -> void:
	var selection := entry._selection
	var retry := selection.get_node("%Retry") as Button
	await entry.session_ready
	check(not selection.get_node("%Join").is_visible_in_tree(), "saved name skips Join")
	var closed: Array = await entry._attempt.closed
	check(closed[0] == "denied", "host refused the join")
	check(retry.is_visible_in_tree() and retry.text == "Try again" and not retry.disabled,
		"picture refusal offers retry")
	check(not selection.get_node("%Join").is_visible_in_tree() and entry._attempt == null
		and not entry._playing and root.mode == mode, "no Join, attempt or mode change on refusal")
	var message := selection.get_node("%Message") as Label
	check(message.is_visible_in_tree() and message.text == "The picture could not be started. Try again. If it keeps happening, restart the game on the host.",
		"denial message delivered")


## Goes to one of the panel's pages by its button, then expects a control there.
func open_page(panel: Control, page: String, control: String) -> void:
	# A tall panel can show every setting on a single page.
	if page == "Performance" and not panel.get_node("%ProfileFields").categories:
		page = "Settings"
	panel.get_node("%Nav").get_node(page).pressed.emit()
	check(panel.get_node(control).is_visible_in_tree(), "%s page shows %s" % [page, control])


func check_transport() -> void:
	var live := entry._attempt.view.live_client()
	var socket := address.replace("http://", "ws://")
	check(live.origin == address and live.resource_base.begins_with(address + "/render-stream/"),
		"local resource origin")
	check(live.peer.get_requested_url() == socket + live.resource_base.trim_prefix(address) + "/ws",
		"local stream socket")


func on_offer(_host: Node, _offer: Dictionary) -> void:
	if address.begins_with("http://"):
		check(entry._host.origin == address and _offer.selected == "C", "local live view offer")
		check(entry._attempt._peer.get_requested_url() == address.replace("http://", "ws://") + "/client/session/control",
			"local control socket")
		if carrier.is_empty():
			check(not _offer.get("webTransport", false), "no WebTransport offered")
			entry._attempt.submitted.connect(check_transport)
		else:
			check(_offer.get("webTransport", false) == true, "WebTransport offered and asked for")
			entry._attempt.opening.connect(func() -> void: opened_at = Time.get_ticks_msec())
			# After the entry's own handler, which writes the connecting view's lines.
			entry._attempt.noted.connect(check_noted)
	print("offer ", entry._attempt.generation)
	entry._attempt.closed.connect(func(reason: String, message: String) -> void: print("closed ", reason, " ", message))
	entry._attempt.receipt_sent.connect(func() -> void: receipts.append(_offer.viewGeneration))
	entry._attempt.submitted.connect(func() -> void: playing.emit())
	entry._attempt.action_result.connect(func(result: Dictionary) -> void: results.append(result))


func expected_note() -> String:
	if carrier == "wt-closed":
		return "UDP port %d did not answer. Using the unencrypted connection." % udp_port
	return "%s This game also uses UDP port %d." % [WebTransport.UNVERIFIED, udp_port]


func check_noted() -> void:
	settled_after = Time.get_ticks_msec() - opened_at
	print("Stream settled after %d ms" % settled_after)
	var warning := entry.get_node("%ConnectingWarning") as Label
	print("Connecting view: ", warning.text)
	check(warning.is_visible_in_tree() and warning.text.split("\n").has(expected_note())
		and warning.text.contains("Unencrypted local connection"), "note in the connecting view")


## One view of a host that offers WebTransport: the first picture, what carried it
## and what the player reads about it.
func run_transport() -> void:
	entry._hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await confirm_local()
	await playing
	var attempt := entry._attempt
	var live := attempt.view.live_client()
	check(settled_after >= 0 and attempt.generation == 1, "one connection settled before the first picture")
	check(live.connect_outcome == "open", "the stream's connection opened")
	check(live.resource_base.begins_with(address + "/render-stream/"), "resource base stays the relay's")
	if carrier == "wt":
		check(live.use_web_transport and live.web_transport() != null, "picture over WebTransport")
	else:
		check(not live.use_web_transport and live.web_transport() == null, "picture over the relay")
		check(live.peer.get_requested_url() == live.resource_base.replace("http://", "ws://") + "/ws",
			"relay stream socket")
		check(settled_after >= WebTransport.WAIT_MS - 100 and settled_after < 4500,
			"the relay after the wait for UDP: %d ms" % settled_after)
	await shot("play")
	check(root.get_texture().get_image().get_pixel(640, 360) != Color.BLACK, "picture drawn")
	shortcut(KEY_S)
	var panel := entry._panel
	open_page(panel, "Performance", "%Transport")
	check(panel.get_node("%Transport").text == expected_note(), "note in the settings panel")
	await shot("settings")
	panel.get_node("%Resume").pressed.emit()
	entry._leave()
	# Time for the network thread to send the close before this process ends.
	await create_timer(0.5).timeout
	check(receipts == [1], "one receipt for the view")


## Follow the topmost stream texture from the last live frame through the first
## replacement frame. The host transcript independently checks the injected key.
func replace_picture() -> void:
	var old := entry._attempt
	var samples := 0
	var frozen := 0
	print("fixture replace")
	while true:
		await RenderingServer.frame_post_draw
		var current := entry._attempt
		var shown := entry._way.retained if entry._way.active else current
		if not is_instance_valid(shown) or not shown.image.is_visible_in_tree() or entry._connecting.visible:
			check(false, "missing picture on replacement frame %d" % samples)
			return
		var frame := shown.image.texture.get_image()
		var screen := root.get_texture().get_image()
		if frame == null or frame.is_empty() or frame.get_pixelv(frame.get_size() / 2).v == 0 \
				or screen.get_pixelv(screen.get_size() / 2).v == 0:
			check(false, "empty picture on replacement frame %d" % samples)
			return
		samples += 1
		if entry._way.active:
			frozen += 1
			if shown != old or not old._done or old.allowed or entry._playing \
					or (current != null and current.get_index() >= old.get_index()):
				check(false, "old receiver must be silent and in front until submission")
				return
			key(KEY_P)
			key(KEY_P, false)
		elif current != old:
			break
	check(frozen > 0 and not is_instance_valid(old) and entry._playing and entry._attempt.displayed,
		"replacement sampled %d frames, %d frozen, old receiver freed" % [samples, frozen])


func pointer_checks() -> void:
	var controls := Controls.new()
	var axis := InputEventJoypadMotion.new()
	axis.axis = JOY_AXIS_LEFT_X
	axis.axis_value = -0.7
	check(controls.axis_edges(axis)[0].input == "stickLeft", "analog pad down")
	axis.axis_value = -0.45
	check(controls.axis_edges(axis).is_empty(), "analog pad hysteresis")
	axis.axis_value = 0.75
	var edges := controls.axis_edges(axis)
	check(edges.size() == 2 and not edges[0].pressed and edges[1].input == "stickRight", "analog reversal")
	controls.release_all()
	var mouse := InputEventMouseButton.new()
	mouse.button_index = MOUSE_BUTTON_LEFT
	mouse.pressed = true
	mouse.position = Vector2(5, 5)
	for fit: Rect2 in [Rect2(100, 0, 800, 450), Rect2(0, 100, 800, 450)]:
		var content := Rect2(20, 10, 1600, 900)
		check(controls.translate(mouse, fit, content).is_empty(), "bar press ignored")
		mouse.position = fit.get_center()
		var action := controls.translate(mouse, fit, content)
		check(action.x == 820 and action.y == 460, "presentation coordinates")
		mouse.position = Vector2(5, 5)
		mouse.pressed = false
		check(controls.translate(mouse, fit, content).pressed == false, "drag released in bars")
		mouse.pressed = true


func run() -> void:
	var args := OS.get_cmdline_user_args()
	if args[0] == "stream-identity":
		await identity()
		if not failed:
			print("Native session passed ", passed)
			quit()
		return
	address = args[0]
	folder = args[1]
	if args.size() > 2:
		carrier = args[2]
		udp_port = args[3].to_int()
		# The window's size, which the screenshot checks read from the folder otherwise.
		size_label = "1280x720"
	else:
		size_label = folder.get_file()
	pointer_checks()
	Saved.new(true).remember(args[0], "Stream fixture")
	entry = load("res://shell.tscn").instantiate()
	# A port of its own, so that no host on the network is heard.
	entry.announcements.port = 0
	root.add_child(entry)
	entry.session_ready.connect(on_offer)
	var hosts := entry._hosts
	hosts.settings.auto_join = not address.begins_with("http://")
	# A saved name with an empty list skips the explicit Join, even on HTTP.
	hosts.settings.session_name = "Alex" if hosts.settings.auto_join else ""
	hosts.refresh_settings()
	if not carrier.is_empty():
		await run_transport()
		print("Native session passed ", passed)
		quit()
		return
	if size_label != "1280x720":
		hosts.mobile_controls = true
		hosts.present("")
	var original_mode := root.mode
	await shot("hosts")
	var scroll := hosts.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	scroll.scroll_vertical = 10000
	await shot("hosts-scrolled")
	var saved := hosts._saved.get_child(-1).get_child(0) as Button
	hosts.visibility_changed.connect(func() -> void:
		if hosts.visible:
			_returned.call_deferred())
	saved.pressed.emit()
	entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	await create_timer(0.3).timeout
	check(entry._attempt == null and entry._suspended, "suspend during pending offer")
	entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	check(root.mode == original_mode, "Hosts unchanged during join")
	await confirm_local()
	await playing
	print("fixture submitted")
	var attempt := entry._attempt
	check(attempt.generation == 1 and attempt.revision == 5 and attempt.allowed, "first revision")
	check(root.mode == Window.MODE_FULLSCREEN, "default fullscreen")
	check(entry._button.visible and not entry._panel.visible, "settings available during play")
	check(attempt.view.parameters_only != attempt.host.host_shaders and attempt.view.reject_resource_redirects,
			"receiver follows the negotiated shaders")
	print("Host shaders ", attempt.host.host_shaders)
	await shot("play")
	entry._button.pressed.emit()
	check(entry._panel.visible, "settings button opens panel")
	check(entry._panel.get_node("%LocalWarning").visible == address.begins_with("http://"),
		"the settings show an unencrypted connection")
	entry._panel.get_node("%Resume").pressed.emit()
	key(KEY_CTRL)
	key(KEY_SHIFT)
	key(KEY_ALT)
	check(attempt.controls.held.size() == 3, "forwarded modifiers")
	shortcut(KEY_S)
	check(attempt.controls.held.is_empty() and entry._panel.visible, "shortcut cancels capture")
	key(KEY_CTRL, false)
	key(KEY_SHIFT, false)
	key(KEY_ALT, false)
	key(KEY_A)
	key(KEY_A, false)
	check(attempt.view._report_frame.is_valid(), "metrics started")
	await create_timer(1.15).timeout
	await shot("settings")
	var panel := entry._panel
	open_page(panel, "Session", "%Leave")
	panel.get_node("%Leave").pressed.emit()
	check(panel.confirmation.visible, "Leave asks")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not panel.confirmation.visible and panel.visible, "Back dismisses dialog first")
	open_page(panel, "Performance", "%Rate30")
	panel.get_node("%Rate30").pressed.emit()
	check(not panel.confirmation.visible, "the frame limit applies without a question")
	await attempt.settings_changed
	check(attempt.values.refreshRate == 30, "host applied the frame limit")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not panel.visible and not attempt.view._report_frame.is_valid() and not panel.is_processing(), "Back stops metrics")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(panel.visible, "Back opens settings")
	key(KEY_ESCAPE)
	key(KEY_ESCAPE, false)
	check(not panel.visible, "Escape closes settings")
	key(KEY_ESCAPE)
	key(KEY_ESCAPE, false)
	check(panel.confirmation.visible, "Escape asks to leave")
	key(KEY_ESCAPE)
	key(KEY_ESCAPE, false)
	check(not panel.confirmation.visible, "Escape cancels Leave")
	var pad := InputEventJoypadButton.new()
	pad.button_index = JOY_BUTTON_A
	pad.pressed = true
	root.push_input(pad, true)
	check(attempt.controls.held.has("faceSouth"), "gamepad press")
	entry.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	check(attempt.controls.held.is_empty(), "focus loss releases pad")
	key(KEY_B)
	shortcut(KEY_F)
	check(attempt.controls.held.is_empty() and root.mode == Window.MODE_FULLSCREEN, "unfocused input ignored")
	entry.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	shortcut(KEY_F)
	check(root.mode == Window.MODE_WINDOWED, "fullscreen off")
	shortcut(KEY_F)
	check(root.mode == Window.MODE_FULLSCREEN, "fullscreen on")
	shortcut(KEY_F)
	check(root.mode == Window.MODE_WINDOWED, "single fullscreen toggle")
	await create_timer(0.3).timeout
	check(results.size() == 8, "only balanced game actions reached host")
	var touch := InputEventScreenTouch.new()
	touch.position = attempt.image.size / 2
	touch.pressed = true
	root.push_input(touch, true)
	check(attempt.controls.held.has("left"), "touch captured")
	var previous := root.size
	root.size = Vector2i(360, 640) if previous.x > previous.y else Vector2i(640, 360)
	# The engine may report a resize some frames later.
	for frame in 60:
		await process_frame
		if attempt.controls.held.is_empty():
			break
	await RenderingServer.frame_post_draw
	check(attempt.controls.held.is_empty() and attempt.revision == 5, "rotation balances touch without changing revision")
	touch.pressed = false
	root.push_input(touch, true)
	var wheel := InputEventMouseButton.new()
	wheel.position = attempt.image.size / 2
	wheel.pressed = true
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	root.push_input(wheel, true)
	await create_timer(0.3).timeout
	check(results.size() == 11, "touch edges and wheel reached host")
	root.size = previous
	# A resize drops queued motion, and the engine may report it a frame or two later.
	for frame in 3:
		await process_frame
	for i in 200:
		attempt.send_action({"kind": "move", "x": i, "y": 3})
		attempt.send_action({"kind": "wheel", "ticks": 1, "x": i, "y": 3})
	check(attempt._motion.size() == 2 and attempt._motion.move.x == 199, "burst keeps newest move and wheel")
	await create_timer(0.3).timeout
	check(results.size() == 13 and attempt._pending == 0, "motion paced and acknowledged")
	# Finish one gesture under the same grant, separate from the held key at revocation.
	var before := results.size()
	key(KEY_C)
	key(KEY_C, false)
	while attempt._pending > 0:
		await attempt.action_result
	check(attempt.allowed and attempt.controls.held.is_empty() and results.size() == before + 2
		and results[before].outcome == "ok" and results[before + 1].outcome == "ok", "balanced key acknowledged")
	hosts.edge_settings = true
	var edge := InputEventScreenTouch.new()
	edge.position = Vector2(1, root.size.y / 2)
	edge.pressed = true
	root.push_input(edge, true)
	var drag := InputEventScreenDrag.new()
	drag.position = Vector2(root.size.x / 3, edge.position.y)
	root.push_input(drag, true)
	edge.pressed = false
	root.push_input(edge, true)
	check(panel.visible and attempt.controls.held.is_empty(), "edge swipe opens settings without game input")
	panel.get_node("%Resume").pressed.emit()
	hosts.edge_settings = false
	await replace_picture()
	check(entry._attempt.generation == 2 and entry._attempt.revision == 6, "replacement revision")
	check(root.mode == Window.MODE_WINDOWED, "mode retained on replacement")
	await create_timer(0.3).timeout
	entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(entry._attempt == null and not entry._playing, "suspend")
	await create_timer(0.3).timeout
	entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	await playing
	attempt = entry._attempt
	check(attempt.generation == 3 and attempt.revision == 6 and root.mode == Window.MODE_WINDOWED, "resume with manual mode")
	key(KEY_A)
	var result: Dictionary = await attempt.action_result
	check(attempt.allowed and result.outcome == "ok" and attempt.controls.held.has("KeyA"),
		"key acknowledged and held at revocation")
	print("fixture revoke")
	await attempt.access_changed
	check(not attempt.allowed and attempt.controls.held.is_empty(), "revocation clears controls")
	print("fixture revoked")
	check(OS.read_string_from_stdin() == "R", "host cancelled held input")
	key(KEY_B)
	check(attempt.controls.held.is_empty(), "revoked input blocked")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	open_page(panel, "Session", "%Leave")
	panel.get_node("%Leave").pressed.emit()
	panel.confirmation.get_ok_button().pressed.emit()
	check(hosts.visible and entry._host == null and root.mode == original_mode, "explicit Leave")
	await process_frame
	print("fixture grant")
	await create_timer(0.3).timeout
	if address.begins_with("http://"):
		hosts._player_name.clear()
	hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await confirm_local()
	await playing
	check(entry._attempt.generation == 1 and root.mode == Window.MODE_FULLSCREEN, "fresh session restores fullscreen default")
	await create_timer(0.3).timeout
	entry._leave()
	await process_frame
	print("fixture deny")
	check(OS.read_string_from_stdin() == "D", "host set to deny joins")
	hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await check_refusal(original_mode)
	print("fixture allow")
	check(OS.read_string_from_stdin() == "A", "host allows joins again")
	expected_status = ""
	entry._selection.get_node("%Cancel").pressed.emit()
	await process_frame
	check(hosts.visible and entry._host == null and root.mode == original_mode, "Cancel returns to Hosts")
	check(receipts == [1, 2, 3, 1], "one actual receipt sent per attempt")
	print("Native session passed ", passed)
	quit()


func _returned() -> void:
	if entry._hosts.visible and entry._hosts._status.text != expected_status:
		check(false, entry._hosts._status.text)
