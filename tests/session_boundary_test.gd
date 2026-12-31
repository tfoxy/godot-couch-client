extends SceneTree

const Host = preload("res://shell/session/host.gd")
const Origin = preload("res://shell/net/host_origin.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")
const Entry = preload("res://shell/session/entry.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")
const HostsScene = preload("res://shell/ui/hosts_screen.tscn")
const PanelRow = preload("res://shell/session/setting_row.gd")
const WebTransport = preload("res://shell/session/web_transport.gd")

var failed := 0
var passed := 0
var toggles := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		print("FAIL ", label)
		failed += 1


func check_origins() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://origins.json"))
	for vector: Dictionary in vectors.cases:
		var expected: String = vector.origin if vector.origin != null else ""
		if not expected.is_empty() and expected.count(":") == 1:
			expected += ":443" if vector.secure else ":80"
		check(Origin.session_origin(vector.input) == expected, "session origin '%s'" % vector.input)
	print("Origin vectors: ", vectors.cases.size())
	check(Origin.session_origin("http://10.1.2.3") == "http://10.1.2.3:80", "HTTP default port")
	for value: String in ["127.0.0.2", "10.0.0.0.", "10.+1.0.1", "10.0.0.1//", "http://10.0.0.1:"]:
		check(Origin.session_origin(value).is_empty(), value)


func check_links() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://links.json"))
	for vector: Dictionary in vectors.cases:
		var expected: String = vector.origin if vector.origin != null else ""
		if not expected.is_empty() and expected.count(":") == 1:
			expected += ":443" if expected.begins_with("https:") else ":80"
		check(Origin.session_origin(Origin.entered_address(vector.input)) == expected, "entered '%s'" % vector.input)
	print("Link vectors: ", vectors.cases.size())


## Exporting packs each scene again, which drops nodes added inside an instanced
## scene that is not marked editable. The app would then start without them.
func check_exported_scenes(folder: String = "res://shell") -> void:
	for child: String in DirAccess.get_directories_at(folder):
		check_exported_scenes(folder.path_join(child))
	for file: String in DirAccess.get_files_at(folder):
		if file.get_extension() != "tscn":
			continue
		var scene := load(folder.path_join(file)) as PackedScene
		var before := scene.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
		var packed := PackedScene.new()
		check(packed.pack(before) == OK, "%s packs again" % file)
		var after := packed.instantiate()
		for node: Node in before.find_children("*", "", true, false):
			# The engine makes nodes named with an @ itself, such as scroll bars.
			if not str(node.name).begins_with("@"):
				var path := before.get_path_to(node)
				check(after.has_node(path), "%s keeps %s when exported" % [file, path])
		for scene_root: Node in [before, after]:
			# Screens adopt the nodes they make in _ready, which does not run here.
			for node: Node in [scene_root] + scene_root.find_children("*", "", true, false):
				for made: String in ["confirmation", "_discovery"]:
					if made in node:
						node.get(made).free()
			scene_root.free()


func has_line(row: Control, text: String) -> bool:
	for label: Label in row.find_children("*", "Label", true, false):
		if label.text == text and label.is_visible_in_tree() and label.get_visible_line_count() > 0:
			return true
	return false


func first_saved(list: VBoxContainer) -> Control:
	return list.find_children("*", "HBoxContainer", false, false)[0] as Control


func check_hosts(entry: Entry, local: String) -> void:
	var screen := entry._hosts
	var discovery := screen._discovery
	var warning := "Unencrypted local connection"
	var before := screen.saved_hosts.list()
	var secure_row := first_saved(screen._saved)
	check(discovery.is_processing() and not screen._nearby.is_visible_in_tree(), "layered discovery starts")
	check(screen._status.text.is_empty() and screen._player_name.visible, "saved host without a name")
	for address: String in ["game.local", "203.0.113.9", "192.168.01.5", "::1", "192.168.1.5"]:
		var reply := JSON.stringify({"t": "couchcoop-host", "v": 1, "host": address, "port": 13337,
			"name": "Nearby", "url": "https://other.example"})
		discovery.host_found.emit(discovery._decode_reply(reply.to_utf8_buffer()))
	await process_frame
	await process_frame
	var origin := "http://192.168.1.5:13337"
	check(screen._nearby_rows.keys() == [origin], "only eligible HTTP advertisements appear")
	check(has_line(screen._nearby_rows[origin], warning), "nearby HTTP warning")
	check(screen.saved_hosts.list() == before and first_saved(screen._saved) == secure_row
		and has_line(secure_row, "Secure") and not has_line(secure_row, warning), "preserve saved HTTPS row")
	discovery.host_lost.emit("http://game.local:13337")
	discovery.host_lost.emit(origin)
	check(screen._nearby_rows.is_empty() and not screen._nearby.visible, "lost and ignored hosts")
	screen._address.text = "game.example:13337"
	screen._connect_address()
	check(screen._status.text == "Enter HTTPS, localhost, the computer’s name, or a home or Tailscale IPv4 address.", "refusal explains HTTPS")
	discovery.host_found.emit({"name": "Local", "origin": local})
	check(entry._host == null, "no request before selection")
	var button := screen._nearby_rows[local].get_child(0) as Button
	button.pressed.emit()
	check(not discovery.is_processing() and screen._nearby_rows.is_empty(), "selecting stops discovery")
	var connecting := entry.get_node("%ConnectingWarning") as Label
	check(entry._host.origin == local and connecting.is_visible_in_tree() and connecting.text == warning,
		"selected HTTP host shows connecting warning")
	await entry._selection.visibility_changed
	check(entry._attempt == null, "discovered host waits for Join")
	entry.return_to_hosts("")
	await process_frame
	await process_frame
	check(discovery.is_processing() and has_line(first_saved(screen._saved), warning),
		"return restarts discovery and labels saved HTTP")
	entry._hosts.host_selected.disconnect(entry._connect_host)
	var selected: Array[String] = []
	screen.host_selected.connect(func(value: String, _name: String) -> void: selected.append(value))
	screen._address.text = "192.168.1.5:13337"
	screen._connect_address()
	check(selected == [origin] and screen._address.text == "192.168.1.5:13337", "manual local address")
	screen._address.text = "\u00a0 https://client.example/#host=192.168.1.5 \u00a0"
	screen.get_node("%Connect").pressed.emit()
	check(selected == [origin, origin] and screen._address.text == origin, "pasted link shows its address")
	var refused := "https://client.example/#host=http://203.0.113.9:13337"
	screen._address.text = refused
	screen._status.text = ""
	screen._address.text_submitted.emit(refused)
	check(selected.size() == 2 and screen._address.text == refused and screen._status.text == "Enter HTTPS, localhost, the computer’s name, or a home or Tailscale IPv4 address.",
		"refused link stays in the box")
	screen.layered = false
	screen._address.text = "https://client.example/#host=192.168.1.5"
	screen._connect_address()
	check(selected.size() == 2 and screen._status.text == "Enter a host or host:port.", "legacy address stays strict")
	screen.layered = true


func settle() -> void:
	for i: int in 3:
		await process_frame


## Every shown control is a 44-unit target inside the list's width, and can be scrolled wholly into view.
func check_controls(screen: Control, at: String) -> void:
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var slack: float = screen.get_node("SafeArea").scale.y + 1
	for control: Control in scroll.find_children("*", "Control", true, false):
		if not control.is_visible_in_tree() or not (control is BaseButton or control is LineEdit):
			continue
		check(control.size.x >= 44 and control.size.y >= 44, "%s target %s: %s" % [at, control.name, control.size])
		scroll.ensure_control_visible(control)
		await process_frame
		check(scroll.get_global_rect().grow(slack).encloses(control.get_global_rect()),
			"%s reachable %s: %s in %s" % [at, control.name, control.get_global_rect(), scroll.get_global_rect()])
	for label: Label in scroll.find_children("*", "Label", true, false):
		if label.is_visible_in_tree() and label.autowrap_mode != TextServer.AUTOWRAP_OFF and not label.text.is_empty():
			check(label.get_visible_line_count() == label.get_line_count(), "%s whole text '%s'" % [at, label.text])


func click(control: Control, at: Vector2) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		event.position = control.get_global_transform_with_canvas() * at
		event.global_position = event.position
		Input.parse_input_event(event)
		Input.flush_buffered_events()


## The Hosts switches look like the session panel's, sit in line with the fields
## and are pressed by their whole row.
func check_switches(screen: Entry.HostsScreen) -> void:
	var panel_row := PanelRow.new("Switch")
	screen.add_child(panel_row)
	panel_row.add_switch()
	var size := Vector2(screen.get_theme_constant("switch_width", "Couch"),
		screen.get_theme_constant("switch_height", "Couch"))
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var field := screen.get_node("%PlayerName") as LineEdit
	var inset := field.get_theme_stylebox("normal")
	for unique: String in ["AutoJoin"]:
		var button := screen.get_node("%" + unique) as CheckButton
		for on: bool in [false, true]:
			for enabled: bool in [false, true]:
				var icon := ("checked" if on else "unchecked") + ("" if enabled else "_disabled")
				var shown := button.get_theme_icon(icon)
				var panel: Texture2D = panel_row._switch.texture(panel_row, on, enabled)
				check(shown.get_size() == size and shown.get_image().get_size() == Vector2i(size) * 4
					and shown.get_image().get_data() == panel.get_image().get_data(),
					"%s %s is the panel's switch: %s" % [unique, icon, shown.get_size()])
				check(button.get_theme_icon(icon + "_mirrored") == shown, "%s %s mirrored" % [unique, icon])
		# The engine fits the switch into the icon limit when it draws it.
		var bare := button.duplicate(0) as CheckButton
		bare.text = ""
		button.get_parent().add_child(bare)
		var padding := bare.get_theme_stylebox("normal").get_minimum_size()
		check(bare.get_minimum_size().x == size.x + padding.x, "%s drawn at its full width: %s" % [unique, bare.get_minimum_size()])
		bare.free()
		scroll.ensure_control_visible(button)
		await settle()
		var row := button.get_global_rect()
		var wide := field.get_global_rect()
		check(button.size.y >= 44 and absf(row.position.x - wide.position.x) < 1 and absf(row.end.x - wide.end.x) < 1,
			"%s row spans the fields: %s, %s" % [unique, row, wide])
		var box := button.get_theme_stylebox("normal")
		check(box.get_margin(SIDE_LEFT) == inset.get_margin(SIDE_LEFT)
			and box.get_margin(SIDE_RIGHT) == inset.get_margin(SIDE_RIGHT), "%s inset as a field's text" % unique)
		# Its label, the gap before the switch and the switch itself all press it.
		for x: float in [box.get_margin(SIDE_LEFT) + 2, button.size.x / 2,
				button.size.x - box.get_margin(SIDE_RIGHT) - size.x / 2]:
			var was := button.button_pressed
			click(button, Vector2(x, button.size.y / 2))
			await settle()
			check(button.button_pressed != was, "%s pressed at %d" % [unique, x])
			button.button_pressed = was
	# The state shows by the knob's side, and an off switch keeps its edge.
	var off := (screen.get_node("%AutoJoin") as Control).get_theme_icon("unchecked").get_image()
	var on := (screen.get_node("%AutoJoin") as Control).get_theme_icon("checked").get_image()
	var left := Vector2i(off.get_height() / 2, off.get_height() / 2)
	var right := Vector2i(off.get_width() - off.get_height() / 2, off.get_height() / 2)
	for pixel: Array in [[off, left, "muted", "off knob"], [off, right, "ground", "off empty side"],
			[off, Vector2i(off.get_width() / 2, 1), "edge", "off edge"], [on, right, "on_accent", "on knob"],
			[on, left, "accent", "on fill"]]:
		var image: Image = pixel[0]
		var at: Vector2i = pixel[1]
		var found := image.get_pixelv(at)
		check(found.to_html() == screen.get_theme_color(pixel[2], "Couch").to_html(), "%s: %s" % [pixel[3], found.to_html()])
	panel_row.free()


func check_layout(entry: Entry) -> void:
	var screen := entry._hosts
	var theme: Theme = screen.theme
	var long := "A".repeat(200)
	screen.saved_hosts.remember("http://192.168.1.7:13337", long)
	screen.saved_hosts.remember("https://%s.example:8443" % "b".repeat(60), "")
	screen.saved_hosts.remember("https://studio.example:8443", "客厅电脑".repeat(20))
	screen.mobile_controls = true
	screen.present("")
	var form := screen.get_node("%Form") as Control
	var lists := screen.get_node("%Lists") as Control
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var original: Vector2i = root.size
	for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = window
		await settle()
		await check_switches(screen)
	for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400), Vector2i(3440, 1080)]:
		root.size = window
		await settle()
		var at := "hosts %dx%d" % [window.x, window.y]
		var left := lists.get_global_rect()
		var right := form.get_global_rect()
		if window.x > window.y:
			check(left.end.x <= right.position.x and absf(left.position.y - right.position.y) < 1,
				"%s lists left of the form: %s %s" % [at, left, right])
		else:
			check(left.end.y <= right.position.y, "%s lists above the form: %s %s" % [at, right, left])
		var body := screen.get_node("SafeArea/Margin/Body") as Control
		check(body.size.x <= screen.get_theme_constant("hosts_width", "Couch") + 1, "%s width %s" % [at, body.size])
		for row: Node in screen._saved.get_children():
			if not row is HBoxContainer:
				continue
			var choose := row.get_child(0) as Button
			var forget := row.get_child(1) as Button
			check(choose.size.y >= 52, "%s row height %s" % [at, choose.size])
			check(forget.size == Vector2(44, 44) and forget.icon != null and forget.text.is_empty()
				and forget.accessibility_name.begins_with("Forget http"), "%s forget %s" % [at, forget.size])
			for label: Label in choose.find_children("*", "Label", true, false):
				check(label.get_visible_line_count() > 0 and choose.get_global_rect().grow(1).encloses(
					label.get_global_rect()), "%s line inside its row: %s" % [at, label.text])
				if label.text == "Unencrypted local connection":
					check(label.get_theme_color("font_color") == screen.get_theme_color("all_seats", "Couch")
						and label.get_visible_line_count() == label.get_line_count(), "%s amber warning" % at)
		await check_controls(screen, at)
		screen.theme = doubled(theme)
		await settle()
		await check_controls(screen, at + " large text")
		screen.theme = theme
		await settle()
	# The focused control stays in view when the screen changes shape.
	root.size = Vector2i(1080, 2400)
	await settle()
	var last := screen._saved.get_child(-1).get_child(0) as Button
	last.grab_focus()
	await settle()
	for window: Vector2i in [Vector2i(2400, 1080), Vector2i(1280, 720), Vector2i(1080, 2400)]:
		root.size = window
		await settle()
		check(last.has_focus() and scroll.get_global_rect().grow(screen.get_node("SafeArea").scale.y + 1)
			.encloses(last.get_global_rect()), "focus in view at %s" % window)
	# Forget removes its own row, and the focus moves to a row that is left.
	var count := screen.saved_hosts.list().size()
	var forget := screen._saved.get_child(-1).get_child(1) as Button
	forget.grab_focus()
	forget.pressed.emit()
	await settle()
	var focused := root.gui_get_focus_owner()
	check(screen.saved_hosts.list().size() == count - 1 and focused != null and screen._saved.is_ancestor_of(focused),
		"focus stays in the saved list after Forget: %s" % focused)
	while not screen.saved_hosts.list().is_empty():
		forget = screen._saved.get_child(-1).get_child(1) as Button
		forget.grab_focus()
		forget.pressed.emit()
		await settle()
	check(screen.get_node("%Connect").has_focus() and not screen._saved.visible,
		"the last Forget leaves the focus on Connect")
	root.size = original
	await settle()


func pad(button: JoyButton, pressed: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func tap(button: JoyButton) -> void:
	pad(button, true)
	pad(button, false)


func tilt(value: float) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = JOY_AXIS_LEFT_Y
	event.axis_value = value
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func check_gamepad(entry: Entry) -> void:
	var screen := entry._hosts
	var connect_button := screen.get_node("%Connect") as Button
	var address := screen._address
	var original: Vector2i = root.size
	root.size = Vector2i(1280, 720)
	screen.saved_hosts.remember("https://one.example:8443", "One")
	screen.saved_hosts.remember("https://two.example:8443", "Two")
	screen.mobile_controls = false
	screen.present("")
	await settle()
	var first := screen._saved.get_child(2).get_child(0) as Button
	check(first.has_focus(), "opens on the first saved host: %s" % root.gui_get_focus_owner())
	var chosen: Array[String] = []
	var remember := func(value: String, _name: String) -> void: chosen.append(value)
	screen.host_selected.connect(remember)
	tap(JOY_BUTTON_A)
	check(chosen == ["https://two.example:8443"], "A chooses the focused host: %s" % [chosen])
	tap(JOY_BUTTON_B)
	check(screen.visible and first.has_focus(), "B does nothing on Hosts")
	tap(JOY_BUTTON_DPAD_DOWN)
	var second := screen._saved.get_child(3).get_child(0) as Button
	check(second.has_focus(), "down moves to the next host: %s" % root.gui_get_focus_owner())
	tilt(-1.0)
	tilt(-0.9)
	check(first.has_focus(), "one tilt of the stick moves once: %s" % root.gui_get_focus_owner())
	tilt(0.0)
	# Saved hosts come first. A disappearing nearby host hands off its focus.
	screen._add_nearby({"origin": "http://192.168.1.5:13337", "name": "Near"})
	screen._add_nearby({"origin": "http://192.168.1.6:13337", "name": "Far"})
	await settle()
	screen.present("")
	await settle()
	var near := screen._nearby_rows["http://192.168.1.5:13337"].get_child(0) as Button
	var far := screen._nearby_rows["http://192.168.1.6:13337"].get_child(0) as Button
	check(screen._saved.get_child(2).get_child(0).has_focus(), "opens on a saved host before nearby hosts")
	near.grab_focus()
	screen._remove_nearby("http://192.168.1.5:13337")
	check(far.has_focus(), "a lost host hands focus to its neighbour: %s" % root.gui_get_focus_owner())
	screen._remove_nearby("http://192.168.1.6:13337")
	check(screen._saved.get_child(2).get_child(0).has_focus(), "or to the default: %s" % root.gui_get_focus_owner())
	screen.host_selected.disconnect(remember)
	for origin: String in ["https://one.example:8443", "https://two.example:8443"]:
		screen.saved_hosts.forget(origin)
	for entry_host: Dictionary in screen.saved_hosts.list():
		screen.saved_hosts.forget(entry_host.origin)
	# With no host, a desktop starts on the address and a phone on Connect.
	screen.present("")
	await settle()
	check(address.has_focus() and address.is_editing(), "no host: the address field")
	tap(JOY_BUTTON_B)
	check(address.has_focus() and not address.is_editing(), "B ends typing")
	tap(JOY_BUTTON_A)
	check(address.is_editing(), "A starts typing")
	tap(JOY_BUTTON_DPAD_RIGHT)
	check(connect_button.has_focus(), "right leaves the field for Connect: %s" % root.gui_get_focus_owner())
	screen.mobile_controls = true
	screen.present("")
	await settle()
	check(connect_button.has_focus() and not address.is_editing(), "a phone starts on Connect")
	tap(JOY_BUTTON_DPAD_LEFT)
	check(address.has_focus() and not address.is_editing(), "a direction opens no keyboard")
	address.release_focus()
	tap(JOY_BUTTON_A)
	check(connect_button.has_focus(), "without focus, A only takes the default")
	# Every control can be reached by directions.
	var seen: Array[Control] = [connect_button]
	var index := 0
	while index < seen.size():
		for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
			var next := seen[index].find_valid_focus_neighbor(side)
			if next != null and next not in seen:
				seen.append(next)
		index += 1
	for control: Control in screen.find_children("*", "Control", true, false):
		if control.is_visible_in_tree() and (control is BaseButton or control is LineEdit):
			check(control in seen, "directions reach %s" % control.name)
	check(seen.all(func(control: Control) -> bool: return screen.is_ancestor_of(control)), "focus stays on Hosts")
	root.size = original


## Controls that lie over each other, or past the sides of the safe area.
func misplaced(screen: Control) -> PackedStringArray:
	var area := (screen.get_node("SafeArea") as Control).get_global_rect().grow(1)
	var shown: Array[Control] = []
	for control: Control in screen.find_children("*", "Control", true, false):
		if control.is_visible_in_tree() and (control is BaseButton or control is LineEdit or control is Label):
			shown.append(control)
	var found := PackedStringArray()
	for index: int in shown.size():
		var rect := shown[index].get_global_rect()
		if rect.position.x < area.position.x or rect.end.x > area.end.x:
			found.append("%s past the side: %s" % [shown[index].name, rect])
		for other: int in range(index + 1, shown.size()):
			if not shown[index].is_ancestor_of(shown[other]) and not shown[other].is_ancestor_of(shown[index]) \
					and rect.grow(-1).intersects(shown[other].get_global_rect()):
				found.append("%s over %s" % [shown[index].name, shown[other].name])
	return found


## Directions, as arrows and a gamepad move, and Tab both reach every control.
func unreached(screen: Control, start: Control) -> PackedStringArray:
	var moved: Array[Control] = [start]
	var index := 0
	while index < moved.size():
		for side: Side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
			var next := moved[index].find_valid_focus_neighbor(side)
			if next != null and next not in moved:
				moved.append(next)
		index += 1
	var tabbed: Array[Control] = []
	var at: Control = start
	while at != null and at not in tabbed:
		tabbed.append(at)
		at = at.find_next_valid_focus()
	var found := PackedStringArray()
	for control: Control in screen.find_children("*", "Control", true, false):
		if control.is_visible_in_tree() and (control is BaseButton or control is LineEdit):
			if control not in moved:
				found.append("directions miss %s" % control.name)
			if control not in tabbed:
				found.append("Tab misses %s" % control.name)
	return found


func focus_in_view(screen: Control) -> bool:
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var focused := root.gui_get_focus_owner()
	return focused != null and scroll.get_global_rect().grow(screen.get_node("SafeArea").scale.y + 1)\
		.encloses(focused.get_global_rect())


## Hosts opens at the top, and scrolls only as far as the focus needs.
func check_opening(screen: Control, at: String) -> void:
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var focused := root.gui_get_focus_owner()
	check(focus_in_view(screen), "%s opens with the focus in view: %s" % [at, focused])
	var content := (screen.get_node("%Sections") as Control).get_global_rect()
	if focused != null and focused.get_global_rect().end.y - content.position.y <= scroll.get_global_rect().size.y:
		check(scroll.scroll_vertical == 0, "%s opens at the top: %d" % [at, scroll.scroll_vertical])


## The row that takes a forgotten one's place is in view; the host is saved again.
func check_forget(screen: Control, at: String) -> void:
	var row: Node = screen._saved.get_child(screen._saved.get_child_count() - 4)
	var gone: Dictionary = screen.saved_hosts.list()[screen.saved_hosts.list().size() - 4]
	var forget := row.get_child(1) as Button
	forget.grab_focus()
	await settle()
	forget.pressed.emit()
	await settle()
	check(focus_in_view(screen), "%s focus in view after Forget: %s" % [at, root.gui_get_focus_owner()])
	screen.saved_hosts.remember(gone.origin, gone.name)


## Hosts with no, a few and the most hosts, at each size, with a cutout and large text.
func check_sweep(entry: Entry) -> void:
	var screen := entry._hosts
	var theme: Theme = screen.theme
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var original: Vector2i = root.size
	var names: Array[String] = ["A".repeat(200), "客厅电脑".repeat(20), "Studio", ""]
	screen.mobile_controls = true
	var reason := "Could not reach the host. " + "x".repeat(120)
	for count: int in [0, 3, 20]:
		for saved: Dictionary in screen.saved_hosts.list():
			screen.saved_hosts.forget(saved.origin)
		for number: int in count:
			var origin := "http://192.168.2.%d:13337" % number if number % 3 == 1 \
				else "https://%s%d.example:8443" % ["b".repeat(50) if number % 2 else "host", number]
			screen.saved_hosts.remember(origin, names[number % names.size()])
		screen.present(reason)
		for number: int in mini(count, 3):
			screen._add_nearby({"origin": "http://192.168.3.%d:13337" % number, "name": names[number]})
		for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
			for cutout: bool in [false, true]:
				for large: bool in [false, true]:
					root.size = window
					Layout.safe_override = Rect2(Vector2(window) * 0.08, Vector2(window) * 0.86) if cutout else Rect2()
					screen.theme = doubled(theme) if large else theme
					screen._fit()
					await settle()
					scroll.scroll_vertical = 0
					await process_frame
					var at := "%d hosts %dx%d%s%s" % [count, window.x, window.y,
						" cutout" if cutout else "", " large" if large else ""]
					var area := (screen.get_node("SafeArea") as Control).get_global_rect()
					check(not cutout or Layout.safe_override.grow(1).encloses(area), "%s inside the cutout" % at)
					check(misplaced(screen).is_empty(), "%s: %s" % [at, misplaced(screen)])
					var missed := unreached(screen, screen._default_focus())
					check(missed.is_empty(), "%s: %s" % [at, missed])
					await check_controls(screen, at)
					screen.present(reason)
					await settle()
					check_opening(screen, at)
					if count == 20:
						await check_forget(screen, at)
		# A screen as the app starts it: no nearby host, and nothing laid out yet.
		Layout.safe_override = Rect2()
		screen.theme = theme
		screen.dismiss()
		for window: Vector2i in [Vector2i(1080, 2400), Vector2i(1280, 720)]:
			root.size = window
			var fresh := HostsScene.instantiate() as Entry.HostsScreen
			fresh.layered = true
			fresh.mobile_controls = true
			fresh.settings = screen.settings
			fresh.saved_hosts = screen.saved_hosts
			fresh._discovery.targets = []
			root.add_child(fresh)
			fresh.present(reason)
			await settle()
			check_opening(fresh, "%d saved hosts first opened %dx%d" % [count, window.x, window.y])
			fresh.dismiss()
			fresh.free()
		screen.present(reason)
	for saved: Dictionary in screen.saved_hosts.list():
		screen.saved_hosts.forget(saved.origin)
	root.size = original
	screen._fit()
	await settle()


func doubled(theme: Theme) -> Theme:
	var large: Theme = theme.duplicate(true)
	large.default_font_size *= 2
	for type: String in large.get_font_size_type_list():
		for item: String in large.get_font_size_list(type):
			large.set_font_size(item, type, large.get_font_size(item, type) * 2)
	return large


func run() -> void:
	check_origins()
	check_links()
	check_exported_scenes()
	for value: String in ["", "http://host:80", "https://host:0", "https://host:65536",
			"https://host/path", "https://host#x", "https://other@host", "https://host//", "https://host?x"]:
		check(Origin.session_origin(value).is_empty(), value)
	check(Origin.session_origin("https://[::1]/") == "https://[::1]:443", "IPv6 default port")
	var saved := Saved.new(true)
	saved.remember("https://game.example:8443", "Game")
	saved.remember("http://legacy:1234", "Legacy")
	check(Saved.new(true).list().size() == 1 and Saved.new().list().is_empty(), "separate host files")
	var local := "http://192.168.1.5:13337"
	var secure := "https://192.168.1.5:13337"
	saved.remember(secure, "Secure")
	saved.remember(local, "Local")
	var entries := Saved.new(true).list()
	check(entries.size() == 3 and entries[0].origin == local and entries[1].origin == secure,
		"both transports persist separately")
	saved.forget(local)
	check(Saved.new(true).list()[0].origin == secure, "forgetting HTTP preserves HTTPS")
	var host := Host.new("https://game.example:8443")
	check(host.control_url() == "wss://game.example:8443/client/session/control", "secure control")
	var base := "/render-stream/" + "a".repeat(32)
	var endpoint := host.relay({"url": base + "/ws", "resourceBase": base})
	check(endpoint.get("url") == "wss://game.example:8443" + base + "/ws", "seat relay")
	for path: String in ["//foreign", base + "/..", base + "?x", "https://game.example:9000", base + "/ws/"]:
		check(host.relay({"resourceBase": path, "url": path + "/ws"}).is_empty(), path)
	check(host.relay({"resourceBase": base, "url": "/other/ws"}).is_empty(), "different route")
	var body := "example".to_utf8_buffer()
	check(Host.matches(body, body.size(), "example".sha256_text()), "artifact")
	check(not Host.matches(body, body.size(), "changed".sha256_text()), "stale artifact")
	check(not Host.matches(body, body.size() - 1, "example".sha256_text()), "size mismatch")
	var view := host.create_view()
	check(view.parameters_only and view.reject_resource_redirects, "strict receiver before enter tree")
	view.free()
	host.host_shaders = true
	view = host.create_view()
	check(not view.parameters_only and view.reject_resource_redirects, "negotiated host shaders")
	view.free()
	host.free()
	host = Host.new(local)
	check(host.control_url() == "ws://192.168.1.5:13337/client/session/control", "local control")
	endpoint = host.relay({"url": base + "/ws", "resourceBase": base})
	check(endpoint.get("url") == "ws://192.168.1.5:13337" + base + "/ws"
		and endpoint.get("resourceBase") == local + base, "local relay and resources")
	for other: String in ["//10.1.2.3", "http://192.168.1.5:9000", "https://192.168.1.5:13337"]:
		check(host.relay({"resourceBase": other + base, "url": other + base + "/ws"}).is_empty(), other)
		check(host.relay({"resourceBase": base, "url": other + base + "/ws"}).is_empty(), "foreign " + other)
	check(not host.relay({"url": base + "/ws", "resourceBase": base, "webTransport": {}}).has("webTransport"),
		"the relay takes no other endpoint")
	# This project has no adapter library.
	WebTransport.adapter_class = &"RefCounted"
	check(not WebTransport.asks(local), "an adapter that cannot be loaded is not listed")
	WebTransport.adapter_class = &"RsWebTransport"
	host.free()
	var actual := Host.new(OS.get_cmdline_user_args()[0])
	root.add_child(actual)
	for reason: String in ["legacy", "legacy", "refused", "unavailable", "invalid_offer", "invalid_offer"]:
		var rejected: Dictionary = await actual.start()
		check(rejected.get("error") == reason, "expected %s, got %s" % [reason, rejected])
	var oversized := await actual.start()
	check(oversized.get("result") == HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, "offer above the byte limit")
	var offer: Dictionary = await actual.start()
	check(offer.get("selected") == "C", "C offer over HTTPS")
	var spec := {"bytes": 3, "sha256": "abc".sha256_text()}
	var valid: Dictionary = await actual.artifact("profile", spec)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "verified profile")
	valid.bytes[0] = 0
	var kept := await actual.artifact("profile", spec)
	check(kept.get("bytes") == "abc".to_utf8_buffer(), "caller cannot change the verified profile")
	var changed: Dictionary = await actual.artifact("profile", {"bytes": 3, "sha256": "def".sha256_text()})
	check(changed.get("error") == "artifact_mismatch", "changed profile")
	var wrong_size := await actual.artifact("profile", {"bytes": 4, "sha256": spec.sha256})
	check(wrong_size.get("error") == "artifact_mismatch", "same digest with wrong size")
	valid = await actual.artifact("predictor", spec)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "same digest in a different kind")
	kept = await actual.artifact("profile", spec)
	check(kept.get("bytes") == "abc".to_utf8_buffer(), "mismatch does not replace verified bytes")
	actual.queue_free()
	actual = Host.new(OS.get_cmdline_user_args()[0])
	root.add_child(actual)
	valid = await actual.artifact("profile", spec, 1)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "profile of a minor")
	actual.queue_free()
	actual = Host.new(OS.get_cmdline_user_args()[1])
	root.add_child(actual)
	var redirect: Dictionary = await actual.start()
	check(redirect.get("error") == "unavailable", "local redirect refused")
	offer = await actual.start()
	check(offer.get("selected") == "C", "C offer over HTTP")
	valid = await actual.artifact("profile", spec)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "local verified profile")
	var predictor: Dictionary = await actual.artifact("predictor", spec)
	check(predictor.has("error"), "local predictor refused without a request")
	actual.queue_free()
	var scene: PackedScene = load("res://shell.tscn")
	var entry := scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	check(entry != null and not entry.has_node("PacksScreen"), "separate layered scene")
	await check_hosts(entry, OS.get_cmdline_user_args()[1])
	await check_layout(entry)
	await check_gamepad(entry)
	await check_sweep(entry)
	await check_discovery(entry)
	await check_narrow(entry)
	await check_hidden_focus(entry)
	await check_name_submit(entry)
	await check_return_message(entry)
	entry.fullscreen_requested.connect(func() -> void: toggles += 1)
	entry._playing = true
	var key := InputEventKey.new()
	key.ctrl_pressed = true
	key.alt_pressed = true
	key.shift_pressed = true
	key.pressed = true
	key.keycode = KEY_F
	entry._input(key)
	key.echo = true
	entry._input(key)
	key.pressed = false
	entry._input(key)
	check(toggles == 1 and entry._consumed.is_empty(), "one toggle per desktop shortcut")
	entry.free()
	print("Session boundary: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)


## Hosts found while the focus is at the lower edge keep it in view, unless it was
## scrolled away by hand.
func check_discovery(entry: Entry) -> void:
	var screen := entry._hosts
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var original: Vector2i = root.size
	for number: int in 20:
		screen.saved_hosts.remember("http://192.168.4.%d:13337" % number, "Studio %d" % number)
	root.size = Vector2i(2400, 1080)
	screen.dismiss()
	screen.present("")
	await settle()
	for step: int in 5:
		tap(JOY_BUTTON_DPAD_DOWN)
		await settle()
	var focused := root.gui_get_focus_owner()
	check(screen._saved.is_ancestor_of(focused) and scroll.scroll_vertical > 0,
		"discovery: a saved host at the lower edge has the focus: %s" % focused)
	for number: int in 2:
		screen._add_nearby({"origin": "http://192.168.5.%d:13337" % number, "name": "Found %d" % number})
	await settle()
	check(focused.has_focus() and focus_in_view(screen), "discovery keeps the focused host in view: %s in %s"
		% [focused.get_global_rect(), scroll.get_global_rect()])
	scroll.scroll_vertical = 0
	await settle()
	screen._add_nearby({"origin": "http://192.168.5.9:13337", "name": "Found later"})
	await settle()
	check(focused.has_focus() and scroll.scroll_vertical == 0, "discovery leaves a manual scroll: %d" % scroll.scroll_vertical)
	screen.dismiss()
	for saved: Dictionary in screen.saved_hosts.list():
		screen.saved_hosts.forget(saved.origin)
	root.size = original
	await settle()


## A wide screen too small for two columns at large text stacks them, so that a
## host's whole row fits the list.
func check_narrow(entry: Entry) -> void:
	var screen := entry._hosts
	var theme: Theme = screen.theme
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var original: Vector2i = root.size
	screen.saved_hosts.remember("http://192.168.1.7:13337", "Studio")
	screen.mobile_controls = true
	screen.theme = doubled(theme)
	for window: Vector2i in [Vector2i(1000, 900), Vector2i(1080, 900)]:
		root.size = window
		screen.present("")
		screen._add_nearby({"origin": "http://192.168.1.8:13337", "name": "Found"})
		await settle()
		var at := "narrow %dx%d large" % [window.x, window.y]
		var form := (screen.get_node("%Form") as Control).get_global_rect()
		var lists := (screen.get_node("%Lists") as Control).get_global_rect()
		check(lists.end.y <= form.position.y, "%s lists above the form: %s %s" % [at, form, lists])
		scroll.scroll_vertical = 0
		await process_frame
		check(misplaced(screen).is_empty(), "%s: %s" % [at, misplaced(screen)])
		for list: VBoxContainer in [screen._nearby, screen._saved]:
			for row: Node in list.get_children():
				if not row is HBoxContainer:
					continue
				var choose := row.get_child(0) as Button
				choose.grab_focus()
				await settle()
				check(choose.size.x >= 44 and choose.size.y >= 52, "%s host target %s" % [at, choose.size])
				check(focus_in_view(screen), "%s the whole row fits the list: %s in %s"
					% [at, choose.get_global_rect(), scroll.get_global_rect()])
				for label: Label in choose.find_children("*", "Label", true, false):
					check(label.get_visible_line_count() == label.get_line_count()
						and choose.get_global_rect().grow(1).encloses(label.get_global_rect()),
						"%s whole line: %s" % [at, label.text])
		await check_controls(screen, at)
		screen.dismiss()
	screen.theme = theme
	for saved: Dictionary in screen.saved_hosts.list():
		screen.saved_hosts.forget(saved.origin)
	root.size = original
	screen.present("")
	await settle()


## An accept input as a gamepad or keyboard sends it; a held key repeats with `echo`.
func accept(way: String, pressed: bool, echo := false) -> void:
	if way == "A":
		if not echo:
			pad(JOY_BUTTON_A, pressed)
		return
	var event := InputEventKey.new()
	event.keycode = {"Enter": KEY_ENTER, "keypad Enter": KEY_KP_ENTER, "Space": KEY_SPACE, "Tab": KEY_TAB}[way]
	event.pressed = pressed
	event.echo = echo
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func wheel_down(over: Control, ticks: int) -> void:
	for tick: int in ticks:
		for pressed: bool in [true, false]:
			var event := InputEventMouseButton.new()
			event.button_index = MOUSE_BUTTON_WHEEL_DOWN
			event.pressed = pressed
			event.position = over.get_global_transform_with_canvas() * (over.size / 2)
			event.global_position = event.position
			Input.parse_input_event(event)
			Input.flush_buffered_events()


## Scrolls until none of the control shows.
func scroll_away(scroll: ScrollContainer, control: Control) -> void:
	for to: int in [int(scroll.get_v_scroll_bar().max_value), 0]:
		scroll.scroll_vertical = to
		await settle()
		if not scroll.get_global_rect().intersects(control.get_global_rect()):
			return


## A or Enter on a focused control that was scrolled out of view only brings it
## back; the next press acts. A click is not held back.
func check_hidden_focus(entry: Entry) -> void:
	var screen := entry._hosts
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var original: Vector2i = root.size
	root.size = Vector2i(1280, 720)
	for number: int in 20:
		screen.saved_hosts.remember("http://192.168.6.%d:13337" % number, "Studio %d" % number)
	screen.mobile_controls = true
	screen.dismiss()
	screen.present("")
	await settle()
	var acted: Array[String] = []
	var note := func(value: String = "") -> void: acted.append(value)
	screen.host_selected.connect(func(value: String, _name: String) -> void: acted.append(value))
	# A saved host is deleted only when its Forget button can be seen.
	tap(JOY_BUTTON_DPAD_RIGHT)
	await settle()
	var forget := root.gui_get_focus_owner() as Button
	check(forget != null and forget.accessibility_name.begins_with("Forget "), "right reaches Forget")
	var count := screen.saved_hosts.list().size()
	for way: String in ["A", "Enter", "keypad Enter", "Space"]:
		wheel_down(scroll, 30)
		await settle()
		check(forget.has_focus() and not scroll.get_global_rect().intersects(forget.get_global_rect()),
			"%s: the wheel scrolls the focused Forget away" % way)
		accept(way, true)
		await settle()
		accept(way, true, true)
		await settle()
		accept(way, false)
		await settle()
		check(screen.saved_hosts.list().size() == count and forget.has_focus() and focus_in_view(screen),
			"%s on a hidden Forget only shows it: %d hosts" % [way, screen.saved_hosts.list().size()])
		if not is_instance_valid(forget) or not forget.has_focus():
			break
	accept("Enter", true)
	accept("Enter", false)
	await settle()
	check(Saved.new(true).list().size() == count - 1, "the next press forgets the host in view")
	# Every other control on the screen waits the same way.
	acted.clear()
	var rows := screen._saved.find_children("*", "HBoxContainer", false, false)
	var buttons: Array[Control] = [screen.get_node("%Connect"), screen.get_node("%AutoJoin"),
		rows[0].get_child(0), rows[-1].get_child(0)]
	for control: BaseButton in buttons:
		control.pressed.connect(note)
		for way: String in ["A", "Enter"]:
			control.grab_focus()
			await scroll_away(scroll, control)
			var was: bool = control.button_pressed
			acted.clear()
			accept(way, true)
			accept(way, false)
			await settle()
			check(acted.is_empty() and control.button_pressed == was and control.has_focus() and focus_in_view(screen),
				"%s on a hidden %s only shows it: %s" % [way, control.name, acted])
			accept(way, true)
			accept(way, false)
			await settle()
			check(not acted.is_empty(), "%s then acts on %s" % [way, control.name])
		control.pressed.disconnect(note)
	for field: LineEdit in [screen._address, screen._player_name]:
		var submitted := func(value: String) -> void: acted.append(value)
		field.text_submitted.connect(submitted)
		for way: String in ["A", "Enter"]:
			for editing: bool in [false, true]:
				field.grab_focus()
				if editing:
					field.edit()
				else:
					field.unedit()
				await scroll_away(scroll, field)
				acted.clear()
				accept(way, true)
				await settle()
				accept(way, true, true)
				await settle()
				accept(way, false)
				await settle()
				check(acted.is_empty() and field.is_editing() == editing and field.has_focus() and focus_in_view(screen),
					"%s on a hidden %s only shows it: %s, editing %s" % [way, field.name, acted, field.is_editing()])
		field.text_submitted.disconnect(submitted)
	# A click acts at once, wherever the focus is.
	var first := rows[0].get_child(0) as Button
	var last := rows[-1].get_child(0) as Button
	first.grab_focus()
	await scroll_away(scroll, first)
	acted.clear()
	click(last, last.size / 2)
	await settle()
	check(not acted.is_empty(), "a click acts while the focus is out of view")
	for connection: Dictionary in screen.host_selected.get_connections():
		screen.host_selected.disconnect(connection.callable)
	screen.dismiss()
	for saved: Dictionary in screen.saved_hosts.list():
		screen.saved_hosts.forget(saved.origin)
	root.size = original
	await settle()


## Enter in Player name saves it and moves on, so Tab and the arrows still have a
## control to start from. The held Enter does nothing to that control.
func check_name_submit(entry: Entry) -> void:
	var screen := entry._hosts
	var name_field := screen._player_name
	var automatic := screen.get_node("%AutoJoin") as CheckButton
	var original: Vector2i = root.size
	var previous: String = screen.settings.session_name
	screen.settings.save_session_name("Previous")
	root.size = Vector2i(1280, 720)
	screen.mobile_controls = false
	screen.dismiss()
	screen.present("")
	await settle()
	for step: int in 6:
		if name_field.has_focus():
			break
		accept("Tab", true)
		accept("Tab", false)
		await settle()
	check(name_field.has_focus() and name_field.is_editing(), "Tab reaches Player name: %s" % root.gui_get_focus_owner())
	name_field.text = "Ann"
	var was: bool = automatic.button_pressed
	accept("Enter", true)
	await settle()
	for repeat: int in 3:
		accept("Enter", true, true)
		await settle()
	accept("Enter", false)
	await settle()
	check(automatic.has_focus(), "Enter in Player name moves to the next control: %s" % root.gui_get_focus_owner())
	check(screen.settings.session_name == "Ann" and automatic.button_pressed == was,
		"the name is saved and the held Enter leaves the switch: %s" % screen.settings.session_name)
	accept("Tab", true)
	accept("Tab", false)
	await settle()
	var focused := root.gui_get_focus_owner()
	check(focused != null and focused != automatic and screen.is_ancestor_of(focused), "Tab moves on: %s" % focused)
	screen.settings.save_session_name(previous)
	root.size = original
	await settle()


func message_in_view(screen: Control) -> bool:
	var scroll := screen.get_node("SafeArea/Margin/Body/Scroll") as ScrollContainer
	var status := screen.get_node("%Status") as Label
	return status.get_visible_line_count() == status.get_line_count() and scroll.get_global_rect()\
		.grow(screen.get_node("SafeArea").scale.y + 1).encloses(status.get_global_rect())


## Back on Hosts with a message, the focus is on Connect and the message stays in
## view as hosts are found. Without one, the first host has the focus.
func check_return_message(entry: Entry) -> void:
	var screen := entry._hosts
	var connect_button := screen.get_node("%Connect") as Button
	var theme: Theme = screen.theme
	var original: Vector2i = root.size
	var reasons: Array[String] = ["Cannot start a session. Check the address or update the host.",
		"The selected seat is unavailable. Choose the host again."]
	screen.saved_hosts.remember("http://192.168.7.1:13337", "Studio")
	screen.mobile_controls = true
	for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400),
			Vector2i(1000, 900), Vector2i(1080, 900)]:
		for cutout: bool in [false, true]:
			for large: bool in [false, true]:
				root.size = window
				Layout.safe_override = Rect2(Vector2(window) * 0.08, Vector2(window) * 0.86) if cutout else Rect2()
				screen.theme = doubled(theme) if large else theme
				for reason: String in reasons:
					var at := "message %dx%d%s%s '%s'" % [window.x, window.y, " cutout" if cutout else "",
						" large" if large else "", reason.left(12)]
					screen.dismiss()
					entry.return_to_hosts(reason)
					await settle()
					check(connect_button.has_focus() and focus_in_view(screen),
						"%s focus on Connect: %s" % [at, root.gui_get_focus_owner()])
					check(message_in_view(screen), "%s shows the message: %s" % [at, screen._status.get_global_rect()])
					for number: int in 5:
						screen._discovery.host_found.emit({"name": "Found %d" % number,
							"origin": "http://192.168.7.%d:13337" % (10 + number)})
					await settle()
					check(connect_button.has_focus() and message_in_view(screen),
						"%s keeps the message as hosts are found: %s" % [at, screen._status.get_global_rect()])
	Layout.safe_override = Rect2()
	screen.theme = theme
	root.size = Vector2i(1280, 720)
	screen.dismiss()
	entry.return_to_hosts("")
	await settle()
	var focused := root.gui_get_focus_owner()
	check(focused != null and screen._saved.is_ancestor_of(focused), "opens on the first host: %s" % focused)
	screen.dismiss()
	for saved: Dictionary in screen.saved_hosts.list():
		screen.saved_hosts.forget(saved.origin)
	root.size = original
	screen.present("")
	await settle()
