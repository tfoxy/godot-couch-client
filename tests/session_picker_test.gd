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
	signal answer
	var waiting := false
	var delayed := ""
	var requests: Array[String] = []
	var paths: Array[String] = []
	var minor := 0
	var languages: Array = []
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
		if waiting or delayed == kind:
			await answer
		if kind == missing:
			return {"error": "unavailable"}
		if kind == "profile":
			return {"bytes": (MINOR_PROFILE if query in ["?minor=1", "?minor=1&lang=fr"] else PROFILE).to_utf8_buffer()}
		var guest := MODULE.hex_decode()
		if kind == "predictor":
			return {"bytes": guest}
		var offered := minor if query.begins_with("?minor=1") else 0
		var translated := query != "?minor=1&lang=en" or languages.is_empty()
		var profile := MINOR_PROFILE if offered > 0 and translated else PROFILE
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
			if not languages.is_empty():
				offer.languages = languages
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
		local_layer := "", preferred := "A", minor := 0, automatic := false, player := "Alex") -> void:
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
	entry._hosts.dismiss()
	entry._hosts.settings.session_name = player
	entry._hosts.settings.auto_join = automatic
	entry._hosts.settings.extra_controls = preferred != "C"
	entry._hosts.settings.local_prediction = preferred == "A"
	entry._connecting.present("Fixture")
	host.port = listener.get_local_port()
	host.with_prediction = with_prediction
	host.requirement = requirement
	host.missing = missing
	entry.add_child(host)
	entry._host = host
	entry._warn("")
	await entry._fetch(host)


func choose(layer: String) -> void:
	check(entry._selection.visible and entry._offer.selected == layer, "selected " + layer)
	button_named("Join").pressed.emit()


func expect_join(layer: String, requests: Array[String], label: String) -> void:
	check(joined == [layer], "%s joined %s (got %s)" % [label, layer, joined])
	check(host.requests == requests, "%s requested %s (got %s)" % [label, requests, host.requests])


func reconnect() -> void:
	joined.clear()
	if entry._attempt == null:
		return
	# The stub transport stops before receiver submission.
	entry._playing = true
	entry._way.finish()
	entry._attempt.event({"type": "disconnect"})
	await entry.session_ready
	await process_frame


func check_local(layer: String, preferred := "A") -> void:
	# A host can describe prediction with requirements also met by a B client.
	await setup(true, "", "movement", layer, preferred)
	check(host.maximum == "B" and "prediction" not in host.capabilities, "HTTP capped at B without prediction")
	check(host.requests == ["offer"] and joined.is_empty() and host.control_calls == 0,
		"HTTP %s waits for Join" % layer)
	check(entry._selection.visible and entry._offer.selected == layer, "HTTP selects the best allowed layer")
	var warning := entry._selection.get_node("%LocalWarning") as Label
	check(warning != null and warning.is_visible_in_tree() and "Unencrypted local connection" in warning.text,
		"HTTP warning before Join")
	if entry._attempt == null:
		entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
		entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
		check(host.control_calls == 0 and entry._selection.visible, "resume still waits for Join")
		choose(layer)
		var expected: Array[String] = ["offer", "offer"]
		if layer == "B":
			expected.append("profile")
		expect_join(layer, expected, "HTTP Join")
		await reconnect()
		expected.append("offer")
		expect_join(layer, expected, "HTTP reconnect")
		check(host.control_calls == 2 and entry._host == host and host.origin == "http://192.168.1.5:13337",
			"HTTP reconnect retains the chosen origin")
		if layer == "B" and preferred == "A" and entry._attempt != null:
			joined.clear()
			entry._attempt._next_seat = "02"
			entry._attempt.event({"type": "disconnect"})
			await create_timer(0.6).timeout
			expected.append("offer")
			expect_join("B", expected, "HTTP seat change")
			check(entry._host == host and entry._selected_seat == "02", "seat change retains the HTTP host")
			joined.clear()
			entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
			entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
			expected.append("offer")
			expect_join("B", expected, "HTTP resume")
			check(entry._host == host and host.origin == "http://192.168.1.5:13337", "resume retains the origin")
	entry.free()


func settle() -> void:
	for i: int in 3:
		await process_frame


func button_named(unique: String) -> Button:
	return entry._selection.get_node("%" + unique) as Button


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


func setup_choice(local_layer := "") -> void:
	await setup(true, "", "prediction", local_layer)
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


func check_choice() -> void:
	var original := root.size
	await setup_choice("B")
	var screen := entry._selection
	for window: Vector2i in WINDOWS:
		root.size = window
		for cutout: bool in [false, true]:
			cut(window, cutout)
			screen._fit()
			await settle()
			var controls: Array[Control] = [screen.get_node("%Header/Settings"), screen.player,
				screen.automatic, button_named("Join"), button_named("Cancel")]
			var at := "name form %s cutout=%s" % [window, cutout]
			check_reach(button_named("Join"), controls, at)
			controls.append(screen.get_node("%LocalWarning"))
			check_cutout(screen, cutout, at)
			check_apart(screen, controls, at)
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
	# A joins once with the focused name. Releasing it never presses Cancel.
	await setup_choice()
	check(button_named("Join").has_focus(), "Join has the focus with a name")
	pad(JOY_BUTTON_A, true)
	await settle()
	var cancel := entry._connecting.get_node("%Cancel") as Button
	expect_join("A", ["offer", "profile", "predictor"], "gamepad A")
	check(cancel.has_focus(), "Connecting takes the focus after the choice")
	pad(JOY_BUTTON_A, false)
	await settle()
	check(entry._host == host and joined == ["A"], "the release of A does not press Cancel")
	entry.free()

	# B on the choice leaves, once.
	await setup_choice()
	pad(JOY_BUTTON_B, true)
	check(entry._host == null and entry._hosts.visible and not entry._selection.visible,
		"B leaves the choice")
	check(entry._selection.gamepad.holds_back_button(), "the held B is not a second Back")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	pad(JOY_BUTTON_B, false)
	check(not entry._selection.gamepad.holds_back_button() and entry._hosts.visible and joined.is_empty(), "B released")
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
	check(button_named("Join").has_focus() and joined.is_empty(), "A first takes the focus")
	focus_owner().release_focus()
	tap(JOY_BUTTON_DPAD_DOWN)
	check(button_named("Join").has_focus(), "a direction first takes the focus")
	entry.free()

	root.size = original


func check_automatic() -> void:
	for local: String in ["", "B", "C"]:
		await setup(true, "", "prediction", local, "A", 0, true, "Last player")
		var expected := "A" if local.is_empty() else local
		check(joined == [expected] and not entry._selection.visible and host.control_calls == 1,
			"automatic join at " + expected)
		check(entry._attempt._join_event().name == "Last player", "uses the saved name")
		check(entry.get_node("%ConnectingWarning").visible == not local.is_empty(), "connecting warning")
		entry.return_to_hosts("")
		check(entry._hosts.visible and entry._host == null and host.control_calls == 1, "no automatic return")
		entry.free()
	await setup(true, "", "prediction", "", "A", 0, true, "")
	var screen := entry._selection
	check(joined.is_empty() and screen.visible and screen.player.text.is_empty()
		and screen.player.has_focus() and button_named("Join").disabled, "never join with the device name")
	screen.player.text_submitted.emit("")
	check(joined.is_empty(), "blank submit ignored")
	screen.player.text = "🐈".repeat(64)
	screen.player.text_changed.emit(screen.player.text)
	check(not button_named("Join").disabled, "a name enables Join")
	screen.player.text_submitted.emit(screen.player.text)
	check(joined == ["A"] and entry._attempt._join_event().name == "🐈".repeat(64), "full name on wire")
	check(Entry.PlayerSettings.new().session_name == "🐈".repeat(64), "name saved for the next join")
	entry.free()


func row(name: String) -> Entry.SessionPanel.Fields.Row:
	return entry._panel.get_node("%ProfileFields").get_node(name)


func settings_button(screen: Control) -> Button:
	return screen.find_child("Settings", true, false) as Button


func check_device_settings() -> void:
	await setup_choice("B")
	var screen := entry._selection
	screen.player.text = "New player"
	var button := settings_button(screen)
	button.grab_focus()
	tap(JOY_BUTTON_A)
	await settle()
	var panel := entry._panel
	check(panel.visible and panel.get_node("%LocalWarning").visible and not panel.get_node("%Leave").visible,
		"selection opens local settings with the warning and no session")
	check(not panel.get_node("%ProfileFields").has_node("Setting0"), "no host frame limit before play")
	var player := row("SessionName").control as LineEdit
	check(player.text == "New player", "the settings start with the edited name")
	player.grab_focus()
	player.edit()
	player.text = "Renamed"
	tap(JOY_BUTTON_DPAD_DOWN)
	check(row("AutoJoin").control.has_focus(), "a direction leaves the field")
	tap(JOY_BUTTON_A)
	tap(JOY_BUTTON_B)
	await settle()
	check(screen.visible and button.has_focus() and screen.player.text == "Renamed"
		and screen.automatic.button_pressed and joined.is_empty(), "closing settings restores selection and focus")
	screen.player.text = "Edited on the join page"
	button.pressed.emit()
	await settle()
	check((row("SessionName").control as LineEdit).text == "Edited on the join page",
		"reopening settings reads the name edited on the join page")
	panel.get_node("%Resume").pressed.emit()
	entry.propagate_notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(entry._hosts.visible and entry._hosts._player_name.text == "Renamed"
		and entry._hosts._auto_join.button_pressed and joined.is_empty(), "Back keeps only edits made in Settings")
	var header := entry._hosts.get_node("%Header/Settings") as Button
	header.grab_focus()
	tap(JOY_BUTTON_A)
	await settle()
	check(panel.visible and not panel.get_node("%LocalWarning").visible, "device settings from Hosts")
	var extra := row("ExtraControls").control as Button
	extra.grab_focus()
	tap(JOY_BUTTON_A)
	check((row("LocalPrediction").control as Button).disabled, "prediction needs extra controls")
	entry.propagate_notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	var saved := Entry.PlayerSettings.new()
	check(header.has_focus() and saved.session_name == "Renamed" and saved.auto_join
		and saved.preferred_layer() == "C", "Back saves the device choices and restores focus")
	entry.free()


func check_pending_settings() -> void:
	for answer_first: bool in [false, true]:
		await setup_choice()
		entry._abandon_offer()
		host.waiting = true
		entry._fetch(host)
		settings_button(entry._connecting).pressed.emit()
		await settle()
		var extra := row("ExtraControls").control as Button
		extra.button_pressed = false
		if answer_first:
			host.waiting = false
			host.answer.emit()
			check(entry._panel.visible and not entry._selection.visible, "the offer waits for Settings")
		if entry._panel.visible:
			entry._panel.get_node("%Resume").pressed.emit()
		if not answer_first:
			host.waiting = false
			host.answer.emit()
		await settle()
		check(entry._selection.visible and entry._offer.selected == "C" and host.control_calls == 0,
			"pending offer respects the new layer, reply first %s" % answer_first)
		entry.free()


func check_live_layer() -> void:
	await setup(true, "", "prediction", "", "A", 0, true)
	# The fixture stops before submitting a picture. Give its panel a metrics source.
	var view := Entry.SessionHost.View.new({} as Dictionary[String, String])
	entry._attempt.view = view
	entry._playing = true
	entry._toggle_panel()
	entry._panel.show_page("controls")
	(row("LocalPrediction").control as Button).button_pressed = false
	entry._panel.get_node("%Resume").pressed.emit()
	await create_timer(0.6).timeout
	check(joined == ["A", "B"] and host.control_calls == 2 and entry._attempt._join_event().name == "Alex",
		"changing the layer during play starts one attempt with the original name")
	view.free()
	entry.free()


## Both requests ask for minor 1; only a host that offered one is asked for its profile.
func check_minor() -> void:
	for minor: int in [0, 1]:
		await setup(true, "", "prediction", "", "A", minor)
		choose("A")
		expect_join("A", ["offer", "profile", "predictor"], "minor %d" % minor)
		var profile := "profile?minor=1" if minor > 0 else "profile"
		check(host.paths == ["offer?minor=1&lang=en", profile, "predictor"], "minor %d asked %s" % [minor, host.paths])
		var active: Object = entry._attempt.profile if entry._attempt != null else null
		var settings: Array = active.definitions.settings if active != null else []
		check(settings.map(func(item: Dictionary) -> String: return item.scope) == (["seat"] if minor > 0 else []),
			"minor %d profile settings %s" % [minor, settings])
		entry.free()


func check_language() -> void:
	var choices := Entry.Texts._choices
	Entry.Texts._choices = PackedStringArray(["en", "fr"])
	var source := FixtureHost.new("https://fixture.example")
	source.minor = 1
	source.languages = ["ja", "fr"]
	var result := await source.start(["stream", "profile", "movement"], "B")
	var file := await source.artifact("profile", result.available[1], result.minor)
	check(file.has("bytes") and source.lang == "fr" and source.paths == [
		"offer?minor=1&lang=en", "offer?minor=1&lang=fr", "profile?minor=1&lang=fr"],
		"matching offer and profile for a second choice")
	source.free()
	Entry.Texts._choices = PackedStringArray()
	source = FixtureHost.new("https://fixture.example")
	source.minor = 1
	source.languages = ["ja", "en"]
	result = await source.start(["stream", "profile", "movement"], "B")
	file = await source.artifact("profile", result.available[1], result.minor)
	check(file.has("bytes") and source.lang.is_empty() and source.paths == [
		"offer?minor=1&lang=en", "offer?minor=1", "profile?minor=1"],
		"host default when English is only the client's fallback")
	source.free()
	Entry.Texts._choices = choices


func check_concurrent() -> void:
	for delayed: String in ["profile", "predictor"]:
		await setup()
		host.delayed = delayed
		choose("A")
		check(host.requests == ["offer", "profile", "predictor"] and joined.is_empty(),
			"both files requested while waiting for " + delayed)
		host.answer.emit()
		expect_join("A", ["offer", "profile", "predictor"], "last reply is " + delayed)
		check(entry._downloads.is_empty(), "released downloads after joining with " + delayed + " last")
		entry.free()
	for delayed: String in ["profile", "predictor"]:
		await setup()
		host.delayed = delayed
		choose("A")
		var pending := entry._downloads[0 if delayed == "profile" else 1]
		var completions: Array[bool] = []
		pending.finished.connect(func() -> void: completions.append(true))
		entry._leave()
		host.answer.emit()
		check(completions.size() == 1 and pending.result.has("error"), "cancel " + delayed + " only once")
		check(joined.is_empty() and entry._profile == null, "ignore late " + delayed + " after leaving")
		entry.free()
	await setup()
	host.waiting = true
	choose("A")
	entry.free()
	check(joined.is_empty(), "free with both files pending")
	await setup(true, "profile")
	host.delayed = "profile"
	choose("A")
	host.answer.emit()
	check(joined == ["C"], "a predictor cannot replace failed controls")
	entry.free()


func check_abandoned_downloads() -> void:
	for delayed: String in ["profile", "predictor"]:
		await setup()
		host.delayed = delayed
		choose("A")
		var downloads := entry._downloads.map(func(file: Entry.Download) -> WeakRef: return weakref(file))
		check(downloads.size() == 2, "observed both downloads while waiting for " + delayed)
		entry._leave()
		await settle()
		check(not is_instance_valid(host), "host freed while waiting for " + delayed)
		check(downloads.all(func(ref: WeakRef) -> bool: return ref.get_ref() == null),
			"leaving releases both downloads while waiting for " + delayed)
		entry.free()


class OrderedHost extends "res://shell/session/host.gd":
	signal old_reply
	signal new_reply
	var pending: Signal
	var reads := 0

	func _read(_kind: String, _limit: int, _query := "") -> Dictionary:
		reads += 1
		if pending == old_reply:
			await old_reply
			return {"bytes": "old".to_utf8_buffer()}
		if pending == new_reply:
			await new_reply
		return {"bytes": "new".to_utf8_buffer()}


func check_reply_order() -> void:
	var old_spec := {"bytes": 3, "sha256": "old".sha256_text()}
	var new_spec := {"bytes": 3, "sha256": "new".sha256_text()}
	for kind: String in ["profile", "predictor"]:
		for order: String in ["old first", "new first", "new cached"]:
			var source := OrderedHost.new("https://fixture.example")
			if order == "new cached":
				await source.artifact(kind, new_spec)
			var older := Entry.Download.new()
			var newer := Entry.Download.new()
			source.pending = source.old_reply
			older.start(source, kind, old_spec)
			source.pending = source.new_reply
			newer.start(source, kind, new_spec)
			source.pending = Signal()
			if order == "old first":
				source.old_reply.emit()
				source.new_reply.emit()
			else:
				source.new_reply.emit()
				source.old_reply.emit()
			check(older.result.get("bytes") == "old".to_utf8_buffer()
				and newer.result.get("bytes") == "new".to_utf8_buffer(), kind + " returns each requested file")
			var result := await source.artifact(kind, new_spec)
			check(source.reads == 2 and result.get("bytes") == "new".to_utf8_buffer(),
				"%s reuses latest digest after both replies (%s)" % [kind, order])
			source.free()


func run() -> void:
	if listener.listen(0, "127.0.0.1") != OK:
		printerr("FAIL could not start picker fixture listener")
		quit(1)
		return
	OS.unset_environment("COUCHCLIENT_SESSION_A")
	OS.unset_environment("COUCHCLIENT_SESSION_B")
	await check_automatic()
	await check_device_settings()
	await check_pending_settings()
	await check_live_layer()
	await check_local("C")
	await check_local("B")
	await check_local("B", "B")
	await check_language()
	await check_minor()
	await check_concurrent()
	await check_abandoned_downloads()
	await check_reply_order()
	await setup()
	check(button_named("Join").has_focus(), "Join has default focus")
	check(host.requests == ["offer"] and joined.is_empty(), "picker fetches only the offer")
	choose("A")
	expect_join("A", ["offer", "profile", "predictor"], "default")
	if entry._attempt != null:
		entry._attempt.event({"type": "fallback", "layer": "B"})
		check(entry._preference == "B" and entry._attempt.profile != null, "runtime A failure keeps B")
		await reconnect()
		expect_join("B", ["offer", "profile", "predictor", "offer"], "after B downgrade")
	if entry._attempt != null:
		entry._attempt.fallback()
		check(entry._preference == "C" and entry._attempt.profile == null, "runtime B failure removes B")
		await reconnect()
		expect_join("C", ["offer", "profile", "predictor", "offer", "offer"], "after C downgrade")
	entry.free()

	await setup(true, "", "prediction", "", "B")
	choose("B")
	expect_join("B", ["offer", "profile"], "explicit B")
	await reconnect()
	expect_join("B", ["offer", "profile", "offer"], "explicit B reconnect")
	entry.free()

	await setup(true, "", "prediction", "", "C")
	choose("C")
	expect_join("C", ["offer"], "explicit C")
	await reconnect()
	expect_join("C", ["offer", "offer"], "explicit C reconnect")
	entry.free()

	await setup(false)
	choose("B")
	expect_join("B", ["offer", "profile"], "B-only host")
	host.with_prediction = true
	await reconnect()
	expect_join("B", ["offer", "profile", "offer"], "new A offer on B reconnect")
	entry.free()

	await setup(true, "predictor")
	choose("A")
	expect_join("B", ["offer", "profile", "predictor"], "failed A")
	await reconnect()
	expect_join("B", ["offer", "profile", "predictor", "offer"], "failed A reconnect")
	entry.free()

	await setup(true, "profile")
	choose("A")
	expect_join("C", ["offer", "profile"], "failed B dependency")
	await reconnect()
	expect_join("C", ["offer", "profile", "offer"], "failed B reconnect")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_A", "0")
	await setup()
	choose("B")
	expect_join("B", ["offer", "profile"], "A=0")
	entry.free()

	await setup(true, "", "movement")
	check(host.maximum == "B" and "prediction" not in host.capabilities, "A disabled")
	choose("B")
	expect_join("B", ["offer", "profile"], "A=0 with minimal requirements")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_A", "1")
	OS.set_environment("COUCHCLIENT_SESSION_B", "0")
	await setup(true, "", "prediction", "", "A", 0, true)
	expect_join("C", ["offer"], "B=0 disables A")
	check(not entry._selection.visible, "C-only client skips layer picker")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_B", "1")
	await check_choice()
	await check_connecting()
	await check_gamepad()
	await check_keyboard()
	listener.stop()
	print("Native session picker: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)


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
	entry._hosts.settings.session_name = "Alex"
	entry._hosts.settings.auto_join = false
	entry._hosts.settings.extra_controls = true
	entry._hosts.settings.local_prediction = true
	host = FixtureHost.new("https://fixture.example")
	host.port = listener.get_local_port()
	entry.add_child(host)
	entry._host = host
	entry._hosts.dismiss()
	entry._connecting.present("Fixture")
	cancel = entry._connecting.get_node("%Cancel") as Button
	await press_enter()
	await entry._fetch(host)
	var primary := button_named("Join")
	check(primary.has_focus(), "the choice takes the focus: %s" % focus_owner())
	await hold_enter()
	await release_enter()
	check(joined.is_empty() and entry._host == host and entry._selection.visible,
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
	button_named("Cancel").grab_focus()
	await press_enter()
	await hold_enter()
	await release_enter()
	await hold_enter()
	await release_enter()
	check(entry._host == null and entry._hosts.visible and joined.is_empty(), "one Enter leaves the choice")
	entry.free()
