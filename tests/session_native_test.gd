extends SceneTree

const Entry = preload("res://shell/session/entry.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")
const Controls = preload("res://shell/session/controls.gd")

var entry: Entry
var passed := 0
var folder: String
var address: String
var results := []
var receipts := []
var denying := false
signal playing


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if not ok:
		print("FAIL ", label)
		quit(1)
		return
	passed += 1
	print("pass ", label)


func shot(label: String) -> void:
	await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check(str(image.get_width()) + "x" + str(image.get_height()) == folder.get_file(), label + " size")
	if label == "play" and folder.get_file() != "1280x720":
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
	var layers := entry.get_node("%Layers") as Control
	await layers.visibility_changed
	await process_frame
	var join := entry.get_node("%JoinStream") as Button
	check(layers.visible and join.is_visible_in_tree() and not join.disabled, "explicit local Join")
	check(entry.get_node("%LocalWarning").visible, "unencrypted warning")
	check(not entry.get_node("%JoinPrediction").visible and not entry.get_node("%JoinProfile").visible,
		"live view only")
	print("fixture before_join")
	check(OS.read_string_from_stdin() == "J", "host checked before Join")
	join.pressed.emit()


## Goes to one of the panel's pages by its button, then expects a control there.
func open_page(panel: Control, page: String, control: String) -> void:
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
		entry._attempt.submitted.connect(check_transport)
	print("offer ", entry._attempt.generation)
	entry._attempt.closed.connect(func(reason: String, message: String) -> void: print("closed ", reason, " ", message))
	entry._attempt.receipt_sent.connect(func() -> void: receipts.append(_offer.viewGeneration))
	entry._attempt.submitted.connect(func() -> void: playing.emit())
	entry._attempt.action_result.connect(func(result: Dictionary) -> void: results.append(result))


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
	address = args[0]
	folder = args[1]
	pointer_checks()
	Saved.new(true).remember(args[0], "Stream fixture")
	entry = load("res://shell.tscn").instantiate()
	root.add_child(entry)
	entry.session_ready.connect(on_offer)
	var hosts := entry._hosts
	if folder.get_file() != "1280x720":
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
	check(not entry._button.visible and not entry._panel.visible, "hidden controls")
	check(attempt.view.parameters_only != attempt.host.host_shaders and attempt.view.reject_resource_redirects,
			"receiver follows the negotiated shaders")
	print("Host shaders ", attempt.host.host_shaders)
	await shot("play")
	hosts.get_node("%ShowSettings").button_pressed = true
	entry._place_button()
	check(entry._button.visible, "opt-in access without Back")
	entry._button.pressed.emit()
	check(entry._panel.visible, "settings button opens panel")
	entry._panel.get_node("%Resume").pressed.emit()
	hosts.get_node("%ShowSettings").button_pressed = false
	entry._place_button()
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
	open_page(panel, "Settings", "%Rate30")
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
	await process_frame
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
	print("fixture replace")
	await playing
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
	hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await confirm_local()
	await playing
	check(entry._attempt.generation == 1 and root.mode == Window.MODE_FULLSCREEN, "fresh session restores fullscreen default")
	await create_timer(0.3).timeout
	entry._leave()
	await process_frame
	denying = true
	print("fixture deny")
	await create_timer(0.25).timeout
	hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await confirm_local()
	await hosts.visibility_changed
	await process_frame
	check(hosts.visible and not entry._playing and entry._host == null and root.mode == original_mode, "denial preserves Hosts and window mode")
	check(hosts._status.text.contains("relay is unavailable"), "denial message delivered")
	check(receipts == [1, 2, 3, 1], "one actual receipt sent per attempt")
	print("Native session passed ", passed)
	quit()


func _returned() -> void:
	if not denying and entry._hosts.visible and entry._hosts._status.text != "You left the session.":
		check(false, entry._hosts._status.text)
