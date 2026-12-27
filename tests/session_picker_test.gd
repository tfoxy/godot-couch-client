extends SceneTree

const Entry = preload("res://shell/session/entry.gd")
const Scene = preload("res://shell/session/entry.tscn")
const Layout = preload("res://shell/ui/screen_layout.gd")
const WINDOWS: Array[Vector2i] = [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]
const WARNING := "Unencrypted local connection"

var passed := 0
var failed := 0
var listener := TCPServer.new()
var entry: Entry
var host: FixtureHost
var joined: Array[String] = []


class FixtureHost extends "res://shell/session/host.gd":
	const PROFILE := '{"schema":1,"settings":[],"presets":[],"actions":[],"seats":[{"id":"02","label":"Second"}],"gestures":{"peek":true,"drag":true,"scroll":true}}'
	# What the query for session minor 1 describes: the seat scope needs the minor.
	const MINOR_PROFILE := '{"schema":1,"settings":[{"key":"freeze","type":"bool","label":"Freeze","default":false,"scope":"seat","group":"readability","applies":"live"}],"presets":[],"actions":[],"seats":[{"id":"02","label":"Second"}],"gestures":{"peek":true,"drag":true,"scroll":true}}'
	# One fixed memory page and a step function that returns zero.
	const MODULE := "0061736d0100000001060160017f017f03020100050401010101071102066d656d6f72790200047374657000000a0601040041000b"
	var requests: Array[String] = []
	var paths: Array[String] = []
	var minor := 0
	var with_prediction := true
	var stream_only := false
	var capabilities: Array
	var maximum: String
	var control_calls := 0
	var requirement := "prediction"
	var missing := ""
	var port: int

	func control_url() -> String:
		control_calls += 1
		return "ws://127.0.0.1:%d" % port

	func start(installed: Array = ["stream"], preference: String = "C", current := Callable()) -> Dictionary:
		capabilities = installed
		maximum = preference
		return await super.start(installed, preference, current)

	func _read(kind: String, _limit: int, query := "") -> Dictionary:
		requests.append(kind)
		paths.append(kind + query)
		if kind == missing:
			return {"error": "unavailable"}
		if kind == "profile":
			return {"bytes": (MINOR_PROFILE if query == "?minor=1" else PROFILE).to_utf8_buffer()}
		var guest := MODULE.hex_decode()
		if kind == "predictor":
			return {"bytes": guest}
		var offered := minor if query == "?minor=1" else 0
		var profile := MINOR_PROFILE if offered > 0 else PROFILE
		var layers: Array[Dictionary] = [
			{"layer": "C", "features": [{"id": "view", "label": "Live view"}],
				"fallback": "Live view required", "requires": ["stream"]},
			{"layer": "B", "features": [{"id": "controls", "label": "Extra controls"}],
				"fallback": "Live view only", "requires": ["profile", "movement"],
				"schema": 1, "bytes": profile.length(), "sha256": profile.sha256_text()},
		]
		if stream_only:
			layers.resize(1)
		elif with_prediction:
			var digest := HashingContext.new()
			digest.start(HashingContext.HASH_SHA256)
			digest.update(guest)
			layers.append({"layer": "A", "features": [{"id": "local", "label": "Local aiming"}],
				"fallback": "Extra controls only", "requires": [requirement],
				"abi": 1, "bytes": guest.size(), "sha256": digest.finish().hex_encode()})
		var offer := {"sessionVersion": 1, "gameId": "fixture", "streamVersions": [24],
			"autoSeat": true, "hostLobby": false, "layers": layers}
		if offered > 0:
			offer.minor = offered
		return {"bytes": JSON.stringify(offer).to_utf8_buffer()}


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func setup(with_prediction := true, missing := "", requirement := "prediction",
		local_layer := "", remembered := "", minor := 0, refused := false) -> void:
	joined.clear()
	entry = Scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry.session_ready.connect(func(_host: Node, offer: Dictionary) -> void:
		joined.append(offer.selected)
		if entry._attempt != null:
			entry._attempt.set_process(false))
	host = FixtureHost.new("https://fixture.example" if local_layer.is_empty() else "http://192.168.1.5:13337")
	host.stream_only = local_layer == "C"
	host.minor = minor
	host.shaders_refused = refused
	entry._preference = remembered
	host.port = listener.get_local_port()
	host.with_prediction = with_prediction
	host.requirement = requirement
	host.missing = missing
	entry.add_child(host)
	entry._host = host
	await entry._fetch(host)


func choose(layer: String) -> void:
	var name: String = {"A": "%JoinPrediction", "B": "%JoinProfile", "C": "%JoinStream"}[layer]
	var button := entry.get_node(name) as Button
	if button.is_visible_in_tree():
		button.pressed.emit()


func expect_join(layer: String, requests: Array[String], label: String) -> void:
	check(joined == [layer], "%s joined %s (got %s)" % [label, layer, joined])
	check(host.requests == requests, "%s requested %s (got %s)" % [label, requests, host.requests])


func reconnect() -> void:
	joined.clear()
	if entry._attempt == null:
		return
	# The stub transport stops before receiver submission.
	entry._playing = true
	entry._retrying = false
	entry._attempt.event({"type": "disconnect"})
	await create_timer(0.6).timeout


func check_local(layer: String, remembered: String = "") -> void:
	# A host can describe prediction with requirements also met by a B client.
	await setup(true, "", "movement", layer, remembered)
	check(host.maximum == "B" and "prediction" not in host.capabilities, "HTTP capped at B without prediction")
	check(host.requests == ["offer"] and joined.is_empty() and host.control_calls == 0,
		"HTTP %s waits for Join" % layer)
	check(entry.get_node("%Layers").visible and not entry.get_node("%JoinPrediction").visible
		and "Local aiming" not in entry.get_node("%List").text, "HTTP hides prediction")
	check(entry.get_node("%JoinProfile").visible == (layer == "B"), "HTTP only shows available layers")
	var warning := entry.get_node_or_null("%LocalWarning") as Label
	check(warning != null and warning.is_visible_in_tree() and "Unencrypted local connection" in warning.text,
		"HTTP warning before Join")
	if entry._attempt == null:
		entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
		entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
		check(host.control_calls == 0 and entry.get_node("%Layers").visible, "resume still waits for Join")
		choose(layer)
		var expected: Array[String] = ["offer", "offer"]
		if layer == "B":
			expected.append("profile")
		expect_join(layer, expected, "HTTP Join")
		await reconnect()
		expected.append("offer")
		if layer == "B":
			expected.append("profile")
		expect_join(layer, expected, "HTTP reconnect")
		check(host.control_calls == 2 and entry._host == host and host.origin == "http://192.168.1.5:13337",
			"HTTP reconnect retains the chosen origin")
		if layer == "B" and remembered.is_empty() and entry._attempt != null:
			joined.clear()
			entry._attempt._next_seat = "02"
			entry._attempt.event({"type": "disconnect"})
			await create_timer(0.6).timeout
			expected.append_array(["offer", "profile"])
			expect_join("B", expected, "HTTP seat change")
			check(entry._host == host and entry._selected_seat == "02", "seat change retains the HTTP host")
			joined.clear()
			entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
			entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
			expected.append_array(["offer", "profile"])
			expect_join("B", expected, "HTTP resume")
			check(entry._host == host and host.origin == "http://192.168.1.5:13337", "resume retains the origin")
	entry.free()


func settle() -> void:
	for i: int in 3:
		await process_frame


func button_named(unique: String) -> Button:
	return entry.get_node("%" + unique) as Button


func focus_owner() -> Control:
	return root.gui_get_focus_owner()


func pad(button: JoyButton, pressed: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func tap(button: JoyButton) -> void:
	pad(button, true)
	pad(button, false)


## The layer choice as a connection shows it: Hosts gone, Connecting under it.
func setup_choice(local_layer := "", with_prediction := true, refused := false) -> void:
	await setup(with_prediction, "", "prediction", local_layer, "", 0, refused)
	entry._hosts.dismiss()
	entry.get_node("%ConnectingWarning").visible = not host.is_secure()
	entry._connecting.present("Fixture")
	await settle()


func doubled(theme: Theme) -> Theme:
	var large: Theme = theme.duplicate(true)
	large.default_font_size *= 2
	for type: String in large.get_font_size_type_list():
		for item: String in large.get_font_size_list(type):
			large.set_font_size(item, type, large.get_font_size(item, type) * 2)
	return large


## Stands in for a display cutout on every side.
func cut(window: Vector2i, cutout: bool) -> void:
	Layout.safe_override = Rect2(Vector2(window) * 0.08, Vector2(window) * 0.86) if cutout else Rect2()


func check_cutout(screen: Control, cutout: bool, at: String) -> void:
	var area := (screen.get_node("SafeArea") as Control).get_global_rect()
	check(not cutout or Layout.safe_override.grow(1).encloses(area), "%s inside the cutout: %s" % [at, area])


## Each shown control is inside the screen and clear of the others, its text whole.
func check_apart(screen: Control, controls: Array[Control], at: String) -> void:
	var area := screen.get_node("SafeArea") as Control
	var bounds := area.get_global_rect().grow(1)
	var shown: Array[Control] = []
	for control: Control in controls:
		if control.is_visible_in_tree():
			shown.append(control)
	for control: Control in shown:
		check(bounds.encloses(control.get_global_rect()), "%s %s inside the screen: %s in %s"
			% [at, control.name, control.get_global_rect(), bounds])
		if control is Button:
			check(control.size.x >= 44 and control.size.y >= 44, "%s %s target %s" % [at, control.name, control.size])
		if control is Label and control.autowrap_mode != TextServer.AUTOWRAP_OFF:
			check(control.get_visible_line_count() == control.get_line_count() and control.get_line_count() > 0,
				"%s %s whole text" % [at, control.name])
	for index: int in shown.size():
		for other: int in range(index + 1, shown.size()):
			check(not shown[index].get_global_rect().grow(-1).intersects(shown[other].get_global_rect()),
				"%s %s clear of %s" % [at, shown[index].name, shown[other].name])


func choice_controls() -> Array[Control]:
	var controls: Array[Control] = [entry.get_node("%Picker/About/Title"), entry.get_node("%LocalWarning"),
		entry.get_node("%Features")]
	for unique: String in ["JoinPrediction", "JoinProfile", "JoinStream", "CancelJoin"]:
		controls.append(button_named(unique))
	return controls


## Every focus move from the choice's controls stays on the choice and reaches all of them.
func check_reach(start: Control, expected: Array[Control], at: String) -> void:
	var seen: Array[Control] = [start]
	var index := 0
	while index < seen.size():
		for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
			var next := seen[index].find_valid_focus_neighbor(side)
			if next != null and next not in seen:
				seen.append(next)
		index += 1
	for control: Control in seen:
		check(control in expected, "%s focus stays on the screen: %s" % [at, control.get_path()])
	for control: Control in expected:
		check(control in seen, "%s focus reaches %s" % [at, control.name])


func check_choice(local_layer: String, with_prediction: bool, primary: String, refused := false) -> void:
	await setup_choice(local_layer, with_prediction, refused)
	var layers := entry.get_node("%Layers") as Control
	var original: Vector2i = root.size
	var theme: Theme = layers.theme
	check(entry.get_node("%Picker/About/Title").text == "Choose how to play", "choice title")
	check(button_named("JoinPrediction").text == "Join with prediction"
		and button_named("JoinProfile").text == "Join with extra controls"
		and button_named("JoinStream").text == "Join with live view only"
		and button_named("CancelJoin").text == "Cancel", "choice button texts")
	var warning := entry.get_node("%LocalWarning") as Label
	check(warning.visible != host.is_secure() and warning.text == WARNING + "\nPrediction needs HTTPS.",
		"the warning shows for HTTP only")
	check((entry.SHADERS_REFUSED in entry.get_node("%List").text) == refused
		and ("hostShaders" in host.capabilities) != refused, "refused shaders are explained and not asked for")
	if not host.is_secure():
		check(warning.get_theme_color("font_color") == layers.get_theme_color("all_seats", "Couch"),
			"amber warning")
	var list := entry.get_node("%List") as Label
	var described: String = list.text
	for variant: Array in [[false, false], [true, false], [false, true], [true, true]]:
		var large: bool = variant[0]
		var cutout: bool = variant[1]
		layers.theme = doubled(theme) if large else theme
		list.text = described + ("\n• " + "W".repeat(200) + "\n• " + "客厅电脑".repeat(60) if cutout else "")
		for window: Vector2i in WINDOWS:
			root.size = window
			cut(window, cutout)
			entry._fit_layers()
			await settle()
			var at := "choice %s %s %dx%d%s%s" % [primary, local_layer, window.x, window.y,
				" large" if large else "", " cutout" if cutout else ""]
			check_cutout(layers, cutout, at)
			check_apart(layers, choice_controls(), at)
			# A tall screen has room for a short list, at any text size.
			if window.x < window.y and not cutout:
				check((entry.get_node("%Features") as Control).size.y >= list.get_combined_minimum_size().y,
					"%s shows the whole list" % at)
			for unique: String in ["JoinPrediction", "JoinProfile", "JoinStream", "CancelJoin"]:
				var button := button_named(unique)
				check((button.theme_type_variation == &"CouchMainButton") == (unique == primary),
					"%s main button is %s, not %s" % [at, primary, unique])
			check(button_named(primary).has_focus(), "%s recommended focus: %s" % [at, focus_owner()])
			var expected: Array[Control] = []
			for control: Control in choice_controls():
				if control.is_visible_in_tree() and control.focus_mode != Control.FOCUS_NONE:
					expected.append(control)
			check_reach(button_named(primary), expected, at)
	layers.theme = theme
	Layout.safe_override = Rect2()
	root.size = original
	entry.free()


func check_connecting() -> void:
	var original: Vector2i = root.size
	await setup_choice("C")
	entry._abandon_offer()
	var screen := entry._connecting
	var theme: Theme = screen.theme
	entry._connecting.present("Studio 客厅电脑 " + "W".repeat(200))
	var message := screen.get_node("%Message") as Label
	var cancel := screen.get_node("%Cancel") as Button
	var warning := entry.get_node("%ConnectingWarning") as Label
	check(message.text.begins_with("Connecting to Studio ") and message.text.ends_with("…"), "connecting text")
	check(cancel.text == "Cancel" and cancel.has_focus(), "Cancel has the focus")
	check(warning.visible and warning.text == WARNING
		and warning.get_theme_color("font_color") == screen.get_theme_color("all_seats", "Couch"),
		"connecting warning")
	for variant: Array in [[false, false], [true, false], [false, true], [true, true]]:
		var large: bool = variant[0]
		var cutout: bool = variant[1]
		screen.theme = doubled(theme) if large else theme
		for window: Vector2i in WINDOWS:
			root.size = window
			cut(window, cutout)
			screen._fit()
			await settle()
			var at := "connecting %dx%d%s%s" % [window.x, window.y, " large" if large else "",
				" cutout" if cutout else ""]
			check_cutout(screen, cutout, at)
			check_apart(screen, [message, cancel, warning], at)
			check(message.get_visible_line_count() == 1
				and message.get_parent().size.y >= message.get_combined_minimum_size().y,
				"%s message line" % at)
			check(cancel.has_focus(), "%s keeps the focus" % at)
	screen.theme = theme
	Layout.safe_override = Rect2()
	root.size = original
	entry.free()


func check_gamepad() -> void:
	var original: Vector2i = root.size
	root.size = Vector2i(1280, 720)
	# A joins with the focused choice, and its release does nothing on Connecting.
	await setup_choice()
	tap(JOY_BUTTON_DPAD_DOWN)
	check(focus_owner() == button_named("JoinProfile"), "down moves to the next choice: %s" % focus_owner())
	pad(JOY_BUTTON_A, true)
	await settle()
	var cancel := entry._connecting.get_node("%Cancel") as Button
	expect_join("B", ["offer", "profile"], "gamepad A")
	check(cancel.has_focus(), "Connecting takes the focus after the choice")
	pad(JOY_BUTTON_A, false)
	await settle()
	check(entry._host == host and joined == ["B"], "the release of A does not press Cancel")
	entry.free()

	# B on the choice leaves, once.
	await setup_choice()
	pad(JOY_BUTTON_B, true)
	check(entry._host == null and entry._hosts.visible and not entry.get_node("%Layers").visible,
		"B leaves the choice")
	check(entry._gamepad.holds_back_button(), "the held B is not a second Back")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	pad(JOY_BUTTON_B, false)
	check(not entry._gamepad.holds_back_button() and entry._hosts.visible and joined.is_empty(), "B released")
	await process_frame
	check(focus_owner() != null and entry._hosts.is_ancestor_of(focus_owner()), "Hosts has the focus: %s" % focus_owner())
	entry.free()

	# B on Connecting leaves too, and A presses its focused Cancel.
	for button: JoyButton in [JOY_BUTTON_B, JOY_BUTTON_A]:
		await setup_choice()
		entry._abandon_offer()
		entry._connecting.present("Fixture")
		pad(button, true)
		check(entry._host == null and entry._hosts.visible and not entry._connecting.visible,
			"button %d leaves Connecting" % button)
		var focused := focus_owner()
		pad(button, false)
		check(entry._host == null and focus_owner() == focused and focused != null, "one press, one screen")
		entry.free()

	# A press without focus only gives the screen one.
	await setup_choice()
	focus_owner().release_focus()
	tap(JOY_BUTTON_A)
	check(button_named("JoinPrediction").has_focus() and joined.is_empty(), "A first takes the focus")
	focus_owner().release_focus()
	tap(JOY_BUTTON_DPAD_DOWN)
	check(button_named("JoinPrediction").has_focus(), "a direction first takes the focus")
	entry.free()

	# A list too long to show is read with up and down.
	await setup_choice()
	var list := entry.get_node("%List") as Label
	var features := entry.get_node("%Features") as ScrollContainer
	check(features.focus_mode == Control.FOCUS_NONE, "a short list takes no focus")
	list.text = "\n".join(range(60).map(func(line: int) -> String: return "Feature %d %s" % [line, "x".repeat(80)]))
	await settle()
	check(features.focus_mode == Control.FOCUS_ALL, "a long list takes focus")
	for step: int in 4:
		if features.has_focus():
			break
		tap(JOY_BUTTON_DPAD_UP if not features.has_focus() else JOY_BUTTON_DPAD_DOWN)
	if not features.has_focus():
		tap(JOY_BUTTON_DPAD_LEFT)
	check(features.has_focus(), "the gamepad reaches the list: %s" % focus_owner())
	tap(JOY_BUTTON_DPAD_DOWN)
	var scrolled := features.scroll_vertical
	check(scrolled > 0 and features.has_focus(), "down scrolls the list")
	tap(JOY_BUTTON_DPAD_UP)
	check(features.scroll_vertical < scrolled, "up scrolls back")
	features.scroll_vertical = 1000000
	await process_frame
	tap(JOY_BUTTON_DPAD_DOWN)
	tap(JOY_BUTTON_DPAD_RIGHT)
	check(focus_owner() is Button and entry.get_node("%Layers").is_ancestor_of(focus_owner()),
		"the gamepad leaves the list: %s" % focus_owner())
	features.grab_focus()
	list.text = "Live view"
	await settle()
	check(button_named("JoinPrediction").has_focus(), "a list that no longer scrolls gives the focus back")
	entry.free()
	root.size = original


## Both requests ask for minor 1; only a host that offered one is asked for its profile.
func check_minor() -> void:
	for minor: int in [0, 1]:
		await setup(true, "", "prediction", "", "", minor)
		choose("A")
		expect_join("A", ["offer", "profile", "predictor"], "minor %d" % minor)
		var profile := "profile?minor=1" if minor > 0 else "profile"
		check(host.paths == ["offer?minor=1", profile, "predictor"], "minor %d asked %s" % [minor, host.paths])
		var active: Object = entry._attempt.profile if entry._attempt != null else null
		var settings: Array = active.definitions.settings if active != null else []
		check(settings.map(func(item: Dictionary) -> String: return item.scope) == (["seat"] if minor > 0 else []),
			"minor %d profile settings %s" % [minor, settings])
		entry.free()


func run() -> void:
	if listener.listen(0, "127.0.0.1") != OK:
		printerr("FAIL could not start picker fixture listener")
		quit(1)
		return
	OS.unset_environment("COUCHCLIENT_SESSION_A")
	OS.unset_environment("COUCHCLIENT_SESSION_B")
	await check_local("C")
	await check_local("B")
	await check_local("B", "B")
	await check_minor()
	await setup()
	check(entry.get_node("%JoinPrediction").has_focus(), "A has default focus")
	check(host.requests == ["offer"] and joined.is_empty(), "picker fetches only the offer")
	choose("A")
	expect_join("A", ["offer", "profile", "predictor"], "default")
	if entry._attempt != null:
		entry._attempt.event({"type": "fallback", "layer": "B"})
		check(entry._preference == "B" and entry._attempt.profile != null, "runtime A failure keeps B")
		await reconnect()
		expect_join("B", ["offer", "profile", "predictor", "offer", "profile"], "after B downgrade")
	if entry._attempt != null:
		entry._attempt.fallback()
		check(entry._preference == "C" and entry._attempt.profile == null, "runtime B failure removes B")
		await reconnect()
		expect_join("C", ["offer", "profile", "predictor", "offer", "profile", "offer"], "after C downgrade")
	entry.free()

	await setup()
	choose("B")
	expect_join("B", ["offer", "profile"], "explicit B")
	await reconnect()
	expect_join("B", ["offer", "profile", "offer", "profile"], "explicit B reconnect")
	entry.free()

	await setup()
	choose("C")
	expect_join("C", ["offer"], "explicit C")
	await reconnect()
	expect_join("C", ["offer", "offer"], "explicit C reconnect")
	entry.free()

	await setup(false)
	check(entry.get_node("%JoinProfile").has_focus() and not entry.get_node("%JoinPrediction").visible,
		"B-only host focuses B")
	choose("B")
	expect_join("B", ["offer", "profile"], "B-only host")
	host.with_prediction = true
	await reconnect()
	expect_join("B", ["offer", "profile", "offer", "profile"], "new A offer on B reconnect")
	entry.free()

	await setup(true, "predictor")
	choose("A")
	expect_join("B", ["offer", "profile", "predictor"], "failed A")
	await reconnect()
	expect_join("B", ["offer", "profile", "predictor", "offer", "profile"], "failed A reconnect")
	entry.free()

	await setup(true, "profile")
	choose("A")
	expect_join("C", ["offer", "profile"], "failed B dependency")
	await reconnect()
	expect_join("C", ["offer", "profile", "offer"], "failed B reconnect")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_A", "0")
	await setup()
	check(entry.get_node("%JoinProfile").has_focus() and not entry.get_node("%JoinPrediction").visible, "A=0 focuses B")
	choose("B")
	expect_join("B", ["offer", "profile"], "A=0")
	entry.free()

	await setup(true, "", "movement")
	var description: String = entry.get_node("%List").text
	check(entry.get_node("%JoinProfile").has_focus() and not entry.get_node("%JoinPrediction").visible,
		"disabled predictor stays hidden with minimal requirements")
	check("Prediction" not in description and "Local aiming" not in description
		and "Extra controls only" not in description
		and "Extra controls" in description, "only selectable layers are described")
	choose("B")
	expect_join("B", ["offer", "profile"], "A=0 with minimal requirements")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_A", "1")
	OS.set_environment("COUCHCLIENT_SESSION_B", "0")
	await setup()
	expect_join("C", ["offer"], "B=0 disables A")
	check(not entry.get_node("%Layers").visible, "C-only client skips layer picker")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_B", "1")
	await check_choice("", true, "JoinPrediction")
	await check_choice("", false, "JoinProfile")
	await check_choice("B", true, "JoinProfile")
	await check_choice("C", true, "JoinStream")
	await check_choice("B", true, "JoinProfile", true)
	await check_choice("", true, "JoinPrediction", true)
	await check_connecting()
	await check_gamepad()
	await check_choice_fit()
	await check_keyboard()
	await check_narrow_choice()
	listener.stop()
	print("Native session picker: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)


## Large text in a short or narrow window keeps the whole warning and every action
## on screen, and only the feature list scrolls.
func check_choice_fit() -> void:
	for choice: Array in [["B", false], ["C", false], ["", true]]:
		await setup_choice(choice[0], choice[1])
		var layers := entry.get_node("%Layers") as Control
		var original: Vector2i = root.size
		var theme: Theme = layers.theme
		var list := entry.get_node("%List") as Label
		list.text = "\n".join(range(30).map(func(line: int) -> String: return "• Feature %d" % line))
		for large: bool in [false, true]:
			layers.theme = doubled(theme) if large else theme
			for fit: Array in [[Vector2i(1280, 720), Rect2(80, 0, 1120, 720)], [Vector2i(1024, 768), Rect2()],
					[Vector2i(1280, 720), Rect2()]]:
				root.size = fit[0]
				Layout.safe_override = fit[1]
				entry._fit_layers()
				await settle()
				var at := "choice fit %s %s %s%s" % [choice[0], fit[0], fit[1], " large" if large else ""]
				check_cutout(layers, (fit[1] as Rect2).has_area(), at)
				check_apart(layers, choice_controls(), at)
				check((entry.get_node("%Features") as Control).size.y >= 44, "%s list height" % at)
		layers.theme = theme
		Layout.safe_override = Rect2()
		root.size = original
		entry.free()


## A real key event, as a keyboard sends it; a held key repeats with `echo`.
func key(pressed: bool, echo := false) -> void:
	var event := InputEventKey.new()
	event.keycode = KEY_ENTER
	event.pressed = pressed
	event.echo = echo
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func press_enter() -> void:
	key(true)
	await settle()


func hold_enter() -> void:
	for repeat: int in 3:
		key(true, true)
		await settle()


func release_enter() -> void:
	key(false)
	await settle()


## One held Enter does one thing: what it brings into focus waits for a new press.
func check_keyboard() -> void:
	var origin := "https://fixture.example"
	entry = Scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	await settle()
	var hosts := entry._hosts
	var cancel := entry._connecting.get_node("%Cancel") as Button
	# Stands in for a connection that is still waiting for its offer.
	var selected: Array[String] = []
	hosts.host_selected.disconnect(entry._connect_host)
	hosts.host_selected.connect(func(chosen: String, host_name: String) -> void:
		selected.append(chosen)
		hosts.dismiss()
		entry._connecting.present(host_name))
	# The address field submits on the press itself.
	var address := hosts.get_node("%Address") as LineEdit
	address.text = origin
	address.grab_focus()
	address.edit()
	# The scroll that shows the field takes a frame to move it.
	await settle()
	await press_enter()
	check(selected.size() == 1 and cancel.has_focus(), "Enter in the address connects: %s" % focus_owner())
	await hold_enter()
	await release_enter()
	check(selected.size() == 1 and entry._connecting.visible, "the held Enter leaves Cancel alone")
	# Cancel is a press of its own, and the screen it returns to waits for another.
	await press_enter()
	await hold_enter()
	check(entry._connecting.visible, "Cancel waits for the release")
	await release_enter()
	check(hosts.visible and hosts.is_ancestor_of(focus_owner()), "Enter on Cancel returns to Hosts: %s" % focus_owner())
	await hold_enter()
	await release_enter()
	check(selected.size() == 1 and hosts.visible, "a repeat on Hosts connects nothing")
	# A saved host's row connects once, however long Enter is held.
	hosts.saved_hosts.remember(origin, "Fixture")
	hosts.present("")
	await settle()
	for row: Node in hosts._saved.get_children():
		if row is HBoxContainer:
			(row.get_child(0) as Button).grab_focus()
			break
	await press_enter()
	await hold_enter()
	check(selected.size() == 1, "the row waits for the release")
	await release_enter()
	check(selected.size() == 2 and cancel.has_focus(), "Enter on a row connects: %s" % focus_owner())
	await hold_enter()
	await release_enter()
	check(selected.size() == 2 and entry._connecting.visible, "one connection, not cancelled")
	hosts.saved_hosts.forget(origin)
	entry.free()

	# The offer arrives while Enter is held on Connecting's Cancel.
	joined.clear()
	entry = Scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry.session_ready.connect(func(_host: Node, offer: Dictionary) -> void:
		joined.append(offer.selected)
		if entry._attempt != null:
			entry._attempt.set_process(false))
	host = FixtureHost.new("https://fixture.example")
	host.port = listener.get_local_port()
	entry.add_child(host)
	entry._host = host
	entry._hosts.dismiss()
	entry._connecting.present("Fixture")
	cancel = entry._connecting.get_node("%Cancel") as Button
	await press_enter()
	await entry._fetch(host)
	var primary := button_named("JoinPrediction")
	check(primary.has_focus(), "the choice takes the focus: %s" % focus_owner())
	await hold_enter()
	await release_enter()
	check(joined.is_empty() and entry._host == host and entry.get_node("%Layers").visible,
		"the held Enter joins nothing and cancels nothing")
	# A new press joins once, and Connecting's Cancel waits for another.
	await press_enter()
	await hold_enter()
	check(joined.is_empty(), "Join waits for the release")
	await release_enter()
	await hold_enter()
	await release_enter()
	check(joined == ["A"] and entry._host == host and cancel.has_focus(), "one join: %s" % [joined])
	entry.free()

	# The choice's Cancel leaves once.
	await setup_choice()
	button_named("CancelJoin").grab_focus()
	await press_enter()
	await hold_enter()
	await release_enter()
	await hold_enter()
	await release_enter()
	check(entry._host == null and entry._hosts.visible and joined.is_empty(), "one Enter leaves the choice")
	entry.free()


## The stacked choice takes the narrower side margin before an action leaves the
## screen: large text in an almost square window, or beside a wide cutout.
func check_narrow_choice() -> void:
	await setup_choice("B", false)
	var layers := entry.get_node("%Layers") as Control
	var original: Vector2i = root.size
	var theme: Theme = layers.theme
	layers.theme = doubled(theme)
	for fit: Array in [[Vector2i(1000, 900), Rect2()], [Vector2i(1280, 720), Rect2(244, 0, 792, 720)]]:
		root.size = fit[0]
		Layout.safe_override = fit[1]
		entry._fit_layers()
		await settle()
		var at := "narrow choice %s %s large" % [fit[0], fit[1]]
		check_cutout(layers, (fit[1] as Rect2).has_area(), at)
		check_apart(layers, choice_controls(), at)
		check((entry.get_node("%Features") as Control).size.y >= 44, "%s list height" % at)
	layers.theme = theme
	Layout.safe_override = Rect2()
	root.size = original
	entry.free()
