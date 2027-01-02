extends SceneTree
## The session panel's kinds, pages, layout and rows at three window sizes,
## without a host, a socket or rendered pixels.

const PanelScene = preload("res://shell/session/panel.tscn")
const EntryScene = preload("res://shell/session/entry.tscn")
const Fields = preload("res://shell/session/profile_fields.gd")
const Kinds = preload("res://shell/session/setting_kinds.gd")
const Profile = preload("res://shell/session/profile.gd")
const ShaderGuard = preload("res://shell/session/shader_guard.gd")
const Host = preload("res://shell/session/host.gd")
const View = preload("res://shell/session/host.gd").View
const Layout = preload("res://shell/ui/screen_layout.gd")
const Schema = preload("res://shell/session/settings_schema.gd")
const THEME = preload("res://shell/ui/theme.tres")
## Long labels for the limits, as a host might send them.
const LANGUAGES := {
	"es": [["Calidad de las sombras dinámicas del escenario", "Sincronización vertical adaptativa",
			"Desenfoque de movimiento", "Volumen de los efectos de sonido"],
			["Baja", "Media", "Alta", "Máxima calidad"]],
	"zh": [["动态阴影质量与场景细节设置", "垂直同步与帧率限制", "镜头运动模糊强度", "场景音效与环境音量"],
			["低", "中", "高", "当前设备可用的最高画质"]],
}
const SIZES: Array[Vector2i] = [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]


class OfflineAttempt extends "res://shell/session/attempt.gd":
	var events := []
	## Where the picture was each time input reached the game.
	var forwarded := []

	func event(data: Dictionary, _token: int = 0) -> void:
		events.append(data)

	func forward(_input: InputEvent) -> void:
		forwarded.append(image.position if image != null else Vector2.ZERO)


var checks := 0
var failures := 0
var panel: Control


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL ", label)


func setting(key: String, type: String, group: String, scope := "device", extra := {}) -> Dictionary:
	var item := {"key": key, "type": type, "label": key.capitalize(), "group": group, "scope": scope,
		"applies": "live", "default": false}
	if type == "range":
		item.merge({"min": 1, "max": 8, "step": 1, "default": 2}, true)
	item.merge(extra, true)
	return item


func options(labels: Array) -> Dictionary:
	var values := labels.map(func(label: String) -> Dictionary:
		return {"value": label.to_snake_case().replace(" ", "_"), "label": label})
	return {"options": values, "default": values[0].value}


func short_definitions() -> Dictionary:
	return {
		"schema": 1,
		"settings": [
			setting("speed", "range", "performance", "host"),
			setting("pacing", "enum", "performance", "device", options(["Fidelity", "Balanced"])),
			setting("web_only", "bool", "performance", "device", {"platforms": ["web"]}),
			setting("stats", "bool", "display"),
			setting("effects", "enum", "display", "device", options(["Low", "Medium", "High", "Ultra"])),
		],
		"presets": [
			{"id": "fast", "label": "Fast", "values": {"speed": 6}},
			{"id": "smooth", "label": "Smooth", "values": {"speed": 3}},
		],
		"actions": [{"id": "go", "kind": "confirm", "label": "Confirm"}],
		"seats": [{"id": "02", "label": "Second seat"}],
		"gestures": {"peek": true, "drag": true, "scroll": true},
	}


func long_definitions() -> Dictionary:
	var data := short_definitions()
	for index: int in 12:
		data.settings.append(setting("extra_%d" % index, "bool",
				["performance", "display", "sound"][index % 3]))
	return data


func attempt_for(definitions: Variant, allowed := true) -> OfflineAttempt:
	var attempt := OfflineAttempt.new()
	attempt.view = View.new({} as Dictionary[String, String])
	attempt.allowed = allowed
	if definitions != null:
		var profile := Profile.new()
		root.add_child(profile)
		check(profile.start(1, JSON.stringify(definitions).to_utf8_buffer()), "profile starts")
		profile.access(allowed)
		attempt.profile = profile
	return attempt


func resize(window: Vector2i) -> void:
	root.size = window
	await process_frame
	await process_frame
	await process_frame


func open(attempt: OfflineAttempt) -> Fields:
	panel.open(attempt)
	await process_frame
	await process_frame
	return panel.get_node("%ProfileFields")


func done(attempt: OfflineAttempt) -> void:
	panel.close()
	panel._memory.forget()
	if attempt.profile != null:
		attempt.profile.shutdown()
		attempt.profile.free()
	attempt.view.free()
	attempt.free()


func labels_of(rows: Array) -> Array:
	return rows.map(func(row: Fields.Row) -> String: return row.title.text)


func focus() -> Control:
	return root.gui_get_focus_owner()


func _run() -> void:
	kinds()
	panel = PanelScene.instantiate()
	root.add_child(panel)
	panel.hide()
	frame_metrics()
	for window: Vector2i in SIZES:
		await resize(window)
		await layout(window)
		await short_list(window)
		await long_list(window)
	await size_change()
	await sharp_text()
	await kept_place()
	await kept_edits()
	await device_rows()
	await no_settings()
	await motion_rows()
	await shader_guard()
	await live_view()
	await view_only()
	await access_rules()
	await received_values()
	await seat_rules()
	await asking()
	await focus_returns()
	await several_match()
	await preset_availability()
	await unavailable_presets()
	await empty_preset()
	await host_reports()
	await shared_screen_line()
	await updates_keep_focus()
	await help_strip()
	await note_keeps_row()
	await session_page()
	await slider_keys()
	await slider_drag()
	await portrait_picture()
	await rows_by_keys_and_pad()
	await out_of_reach()
	await session_by_pad()
	await stick()
	await dialog_by_keys_and_pad()
	await stale_question()
	await dialog_stick()
	await preset_scope()
	await tabs_keep_focus()
	await long_help_pages()
	await one_group_pages()
	for window: Vector2i in SIZES:
		await resize(window)
		await limits(window)
		for language: String in LANGUAGES:
			await large_text(window, language)
			await long_presets(window, language)
	await held_keys()
	await held_pad()
	await held_leaving()
	await tick_numbers()
	await nothing_reaches_the_game()
	print("Session panel: %d passed, %d failed, 0 skipped" % [checks - failures, failures])
	quit(1 if failures else 0)


func kinds() -> void:
	var device := setting("a", "bool", "display")
	var host := setting("b", "bool", "display", "host")
	var scope := setting("c", "bool", "display", "team")
	var group := setting("d", "bool", "extras", "host")
	check(Kinds.kind(device) == Kinds.DEVICE and Kinds.kind(host) == Kinds.ALL_SEATS, "known kinds")
	check(Kinds.kind({"key": "e"}) == Kinds.DEVICE, "no scope is this device")
	for item: Dictionary in [scope, group]:
		check(Kinds.kind(item) == Kinds.UNKNOWN and not Kinds.sent(Kinds.kind(item)),
				"unknown %s has no kind and is not sent" % item.key)
	check(Kinds.marked(Kinds.ALL_SEATS) and not Kinds.marked(Kinds.DEVICE)
			and not Kinds.marked(Kinds.SEAT), "only all seats is marked")
	check(Kinds.sent(Kinds.SEAT) and Kinds.sent(Kinds.ALL_SEATS) and not Kinds.sent(Kinds.DEVICE),
			"seat and all seats values are sent")
	check(Kinds.widest([device, host] as Array[Dictionary]) == Kinds.ALL_SEATS, "widest kind")
	check(Kinds.widest([host, scope] as Array[Dictionary]) == Kinds.UNKNOWN, "unknown is not widened")
	var web := setting("f", "bool", "display", "host", {"platforms": ["web"]})
	check(Kinds.widest(Kinds.named({"values": {"a": true, "f": true}}, [device, web])) == Kinds.DEVICE,
			"another platform's setting does not count")
	check(Kinds.to_send([device, host, scope, group], {"a": 1, "b": 2, "c": 3, "d": 4}) == {"b": 2},
			"only host values are sent")
	var seat := setting("h", "bool", "readability", "seat")
	check(Kinds.kind(seat) == Kinds.SEAT and Kinds.group(seat) == "readability"
			and Kinds.to_send([seat], {"h": true}) == {"h": true}, "the seat scope is this seat's and is sent")
	var order := Kinds.GROUPS.keys()
	check(order.find("readability") == order.find("display") + 1, "readability follows display")
	var step := setting("g", "range", "display", "device", {"min": 0, "max": 1, "step": 0.1})
	check(Kinds.same(step, 0.3, 0.1 + 0.2) and not Kinds.same(step, 0.3, 0.4), "ticks compare ranges")


func layout(window: Vector2i) -> void:
	var attempt := attempt_for(short_definitions())
	await open(attempt)
	var area: Vector2 = panel.get_node("SafeArea").size
	var card: Control = panel.get_node("%Card")
	var nav: Control = panel.get_node("%NavScroll")
	var portrait := window.y > window.x
	check(portrait == (area.y > area.x), "%s orientation" % window)
	if portrait:
		check(is_equal_approx(card.size.x, area.x) and is_equal_approx(card.size.y, area.y * 0.78)
				and is_equal_approx(card.get_rect().end.y, area.y), "%s sheet of 78%%: %s of %s" % [
					window, card.get_rect(), area])
		check(not panel.get_node("%Rail").visible and nav.get_parent() == panel.get_node("%Main")
				and panel.get_node("%Close").is_visible_in_tree()
				and panel.get_node("%Resume").get_parent() == panel.get_node("%SheetResume"),
				"%s tabs, close and resume on the sheet" % window)
	else:
		var wanted := minf(clampf(area.x * 0.66, 480, 580), area.x)
		check(absf(card.size.x - wanted) < 1 and is_equal_approx(card.get_rect().end.x, area.x)
				and is_equal_approx(card.size.y, area.y), "%s panel on the right: %s of %s" % [
					window, card.get_rect(), area])
		check(panel.get_node("%Rail").visible and nav.get_parent() == panel.get_node("%Rail")
				and not panel.get_node("%Close").is_visible_in_tree()
				and panel.get_node("%Resume").get_parent() == panel.get_node("%RailResume"),
				"%s pages and resume on the rail" % window)
	var screen := panel.get_global_rect()
	var backdrop: Control = panel.get_node("%Backdrop")
	check(is_equal_approx(backdrop.get_global_transform().origin.x + backdrop.size.x * backdrop.scale.x,
			screen.end.x) and is_equal_approx(backdrop.get_global_transform().origin.y
			+ backdrop.size.y * backdrop.scale.y, screen.end.y), "%s background reaches the edge" % window)
	var safe := Rect2(panel.get_node("SafeArea").position, area * panel.get_node("SafeArea").scale)
	for name: String in ["%Resume", "%Fps", "%ProfileScroll", "%Help"]:
		var rect: Rect2 = panel.get_node(name).get_global_transform() \
				* Rect2(Vector2.ZERO, panel.get_node(name).size)
		check(safe.grow(1).encloses(rect), "%s %s inside the safe area: %s" % [window, name, rect])
	for button: Button in panel.get_node("%Nav").get_children():
		check(button.size.x >= 44 and button.size.y >= 44, "%s page button size %s" % [window, button.size])
	done(attempt)


func short_list(window: Vector2i) -> void:
	var attempt := attempt_for(short_definitions())
	var fields := await open(attempt)
	check(Array(fields.pages()) == [Fields.SESSION, Fields.SETTINGS] and fields.page == Fields.SETTINGS,
			"%s one settings page: %s" % [window, fields.pages()])
	var rows := fields.page_rows()
	check(labels_of(rows) == ["Preset", "Speed", "Pacing", "Stats", "Effects"],
			"%s preset first, then groups, without the web row: %s" % [window, labels_of(rows)])
	var headings := fields.get_children().filter(func(node: Node) -> bool:
		return node is Label and node.visible).map(func(label: Label) -> String: return label.text)
	check(headings == ["Performance", "Display"], "%s group headings: %s" % [window, headings])
	check(fields.get_child(0).get("text") == "Performance" and fields.get_child(1) == rows[0],
			"%s preset follows the first heading" % window)
	check(fields.selected == rows[0] and rows[0].theme_type_variation == &"CouchRow"
			and focus() != null and rows[0].is_ancestor_of(focus()), "%s first row selected and focused" % window)
	check(rows[0].mark != null and rows[0].mark.text == "All seats" and rows[1].mark != null
			and rows[2].mark == null, "%s all seats mark" % window)
	for row: Fields.Row in rows:
		check(row.size.y >= 44 and row.title.get_line_count() >= 1 and row.title.size.y > 1,
				"%s row %s is drawn: %s" % [window, row.title.text, row.size])
		var rect := row.body.get_global_rect()
		check(rect.grow(1).encloses(row.control.get_global_rect())
				and rect.grow(1).encloses(row.title.get_global_rect())
				and not row.title.get_global_rect().intersects(row.control.get_global_rect()),
				"%s row %s does not overlap" % [window, row.title.text])
		check(row.focus_target() != null and row.focus_target().size.y >= 44
				and row.focus_target().size.x >= 44, "%s row %s target" % [window, row.title.text])
	check(rows[0].control.find_children("*", "Button", false, false).size() == 2, "preset segments")
	check(rows[1].control.find_children("*", "HSlider", false, false).size() == 1, "range slider")
	check(rows[2].control.find_children("*", "Button", false, false).size() == 2, "short enum segments")
	check(rows[3].control is Button and rows[3].control.toggle_mode, "bool switch")
	check(rows[4].control.get_node_or_null("Previous") != null, "long enum stepper")
	check(panel.find_children("*", "OptionButton", true, false).is_empty()
			and panel.find_children("Apply", "", true, false).is_empty(), "no dropdown, no apply")
	for control: Control in panel.find_children("*", "BaseButton", true, false) \
			+ panel.find_children("*", "Slider", true, false):
		if control.is_visible_in_tree():
			check(not control.accessibility_name.is_empty() or not (control as Button).text.is_empty(),
					"name of %s" % control.get_path())

	var custom: Label = rows[0].control.get_meta("custom")
	check(custom.visible and custom.text == "Custom", "%s no preset matches" % window)
	var stats: Button = rows[3].control
	stats.button_pressed = true
	check(attempt.profile.state.saved.stats and attempt.events.is_empty()
			and not panel.confirmation.visible and stats.accessibility_name == "Stats, on",
			"%s device switch applies at once" % window)
	var segments: Array = rows[2].control.find_children("*", "Button", false, false)
	segments[1].pressed.emit()
	check(attempt.profile.state.saved.pacing == "balanced" and segments[1].button_pressed
			and not segments[0].button_pressed, "%s segment applies" % window)
	var next: Button = rows[4].control.get_node("Next")
	var previous: Button = rows[4].control.get_node("Previous")
	check(previous.disabled, "%s stepper stops at the first choice" % window)
	for step: int in 3:
		next.pressed.emit()
	check(attempt.profile.state.saved.effects == "ultra" and next.disabled and not previous.disabled,
			"%s stepper stops at the last choice" % window)
	var presets: Array = rows[0].control.find_children("*", "Button", false, false)
	presets[0].pressed.emit()
	check(panel.confirmation.visible and attempt.profile.state.saved.speed == 2
			and not presets[0].button_pressed, "%s all seats preset asks first" % window)
	panel.confirmation.get_ok_button().pressed.emit()
	check(attempt.profile.state.saved.speed == 6 and presets[0].button_pressed and not custom.visible
			and attempt.events.size() == 1 and attempt.events[0].values.keys() == ["speed"]
			and attempt.events[0].values.speed == 6,
			"%s confirmed preset is sent: %s" % [window, attempt.events])

	panel.show_page(Fields.SESSION)
	check(fields.page == Fields.SESSION and fields.page_rows().is_empty()
			and fields.get_node("Actions/Action0").is_visible_in_tree() and fields.get_node("Seats/Seat0") != null
			and panel.get_node("%Leave").visible and not panel.get_node("%Help").visible,
			"%s session page" % window)
	panel.show_page(Fields.SETTINGS)
	check(not panel.get_node("%Leave").visible and not fields.get_node("Actions/Action0").is_visible_in_tree(),
			"%s session buttons stay off the settings" % window)
	done(attempt)


func long_list(window: Vector2i) -> void:
	var attempt := attempt_for(long_definitions())
	var fields := await open(attempt)
	if window.y > window.x:
		check(Array(fields.pages()) == [Fields.SESSION, Fields.SETTINGS]
				or Array(fields.pages()) == [Fields.SESSION, "performance", "display", "sound"],
				"%s pages: %s" % [window, fields.pages()])
	else:
		check(Array(fields.pages()) == [Fields.SESSION, "performance", "display", "sound"]
				and fields.page == "performance", "%s a page per group: %s" % [window, fields.pages()])
		check(labels_of(fields.page_rows()).slice(0, 3) == ["Preset", "Speed", "Pacing"],
				"%s preset on the first page" % window)
		panel.show_page("sound")
		check(labels_of(fields.page_rows()) == ["Extra 2", "Extra 5", "Extra 8", "Extra 11"]
				and fields.selected == fields.page_rows()[0]
				and fields.get_children().filter(func(node: Node) -> bool:
					return node is Label and node.visible).is_empty(),
				"%s a category has its own rows and no heading" % window)
		var pressed := panel.get_node("%Nav").get_children().filter(func(button: Button) -> bool:
			return button.button_pressed)
		check(pressed.size() == 1 and pressed[0].text == "Sound", "%s current page button" % window)
	done(attempt)


## Letters are rastered at the size they are shown, also after the window changed while
## the panel was closed, and only the window that shows them is affected.
func sharp_text() -> void:
	var game := SubViewport.new()
	root.add_child(game)
	for window: Vector2i in SIZES:
		panel.hide()
		await resize(window)
		var attempt := attempt_for(short_definitions())
		await open(attempt)
		var shown: float = panel.get_node("SafeArea").scale.y
		check(shown > 1.5 and is_equal_approx(root.get_oversampling(), shown),
				"%s text is rastered at %s, shown at %s" % [window, root.get_oversampling(), shown])
		done(attempt)
	check(is_equal_approx(game.get_oversampling(), 1.0), "the game's picture keeps its own text size")
	game.free()


## Only distinct pictures presented while the panel is open count towards FPS.
func frame_metrics() -> void:
	var attempt := attempt_for(null)
	attempt.view._stream_id = "first"
	attempt.view._last_applied_frame = 7
	panel.open(attempt)
	RenderingServer.frame_post_draw.emit()
	check(panel._frames == 0, "the picture from before measuring does not count")

	attempt.view._last_applied_frame = 8
	attempt.view._last_applied_frame = 10
	RenderingServer.frame_post_draw.emit()
	RenderingServer.frame_post_draw.emit()
	attempt.view._last_applied_frame = 11
	RenderingServer.frame_post_draw.emit()
	check(panel._frames == 2, "only distinct game pictures drawn count towards FPS")
	attempt.view._stream_id = "second"
	RenderingServer.frame_post_draw.emit()
	check(panel._frames == 3, "a new stream may reuse a frame number")
	panel.close()
	attempt.view._last_applied_frame = 12
	RenderingServer.frame_post_draw.emit()
	panel.open(attempt)
	RenderingServer.frame_post_draw.emit()
	check(panel._frames == 0, "pictures from a closed interval stay out of the next run")

	# An earlier listener can close the panel during the same draw signal.
	panel.close()
	RenderingServer.frame_post_draw.connect(panel.close, CONNECT_ONE_SHOT)
	panel.open(attempt)
	attempt.view._last_applied_frame = 13
	RenderingServer.frame_post_draw.emit()
	check(panel._frames == 0 and attempt.view._metrics_frame == -1 and attempt.view._metrics_stream == "",
			"closing during a draw leaves frame markers cleared")
	done(attempt)


## Opening again shows the page, row and scroll the player left, from the same rows for
## a while and from new ones after that. Nothing is measured or updated in between.
func kept_place() -> void:
	for window: Vector2i in SIZES:
		await resize(window)
		var data := long_definitions()
		for index: int in 20:
			data.settings.append(setting("more_%d" % index, "bool", "display"))
		var attempt := attempt_for(data)
		attempt.host = Host.new("https://game.example")
		var fields := await open(attempt)
		var scroll: ScrollContainer = panel.get_node("%ProfileScroll")
		panel.show_page("display")
		await process_frame
		await process_frame
		var rows := fields.page_rows()
		var last: Fields.Row = rows[-1]
		last.focus_target().grab_focus()
		await process_frame
		var at := scroll.scroll_vertical
		check(at > 0 and fields.selected == last, "%s scrolled to the last row: %d" % [window, at])
		check(attempt.view._report_frame.is_valid() and panel.is_processing(), "%s measures while open" % window)
		panel.close()
		check(not attempt.view._report_frame.is_valid() and not panel.is_processing()
				and not RenderingServer.frame_post_draw.is_connected(attempt.view._on_metrics_draw),
				"%s measures nothing while closed" % window)
		check(is_instance_valid(last) and last.is_inside_tree(), "%s keeps the rows" % window)
		await process_frame
		var again := await open(attempt)
		check(again.page_rows() == rows and scroll.scroll_vertical == at and again.page == "display"
				and again.selected == last and focus() == last.focus_target(),
				"%s opens where it was, from the same rows: %s %d %d" % [window, again.page, scroll.scroll_vertical, at])
		check(panel.get_node("%Fps").text == "Measuring…" and attempt.view._report_frame.is_valid(),
				"%s measures anew" % window)
		check(not panel.get_node("%HelpText").text.is_empty() and panel._current_tab().button_pressed, "%s help and tab" % window)
		# Scrolled away from the selected row, as by touch: the list stays, the focus comes to it.
		var middle := at / 2
		scroll.scroll_vertical = middle
		await process_frame
		for unloaded: bool in [false, true]:
			panel.close()
			if unloaded:
				var timer: Timer = panel._memory._timer
				check(not timer.is_stopped() and is_equal_approx(timer.wait_time, 120), "%s frees the rows later" % window)
				timer.timeout.emit()
				check(fields.get_child_count() == 0 and panel._memory._built.is_empty(), "%s freed the rows" % window)
			await process_frame
			await open(attempt)
			await process_frame
			var list := scroll.get_global_rect().grow(panel.get_node("SafeArea").scale.y + 1)
			check(fields.page == "display" and scroll.scroll_vertical == middle, "%s unloaded=%s keeps the scroll: %d %d" % [
					window, unloaded, scroll.scroll_vertical, middle])
			check(focus() != null and list.encloses(focus().get_global_rect()), "%s unloaded=%s focus in view: %s" % [
					window, unloaded, focus()])
			check(panel._memory._timer.is_stopped(), "%s nothing is freed while open" % window)
		# A window that changed while the panel was closed keeps the page and the row in view.
		(fields.page_rows()[-1] as Fields.Row).focus_target().grab_focus()
		await process_frame
		panel.close()
		await resize(SIZES[(SIZES.find(window) + 1) % 3])
		await open(attempt)
		await process_frame
		await process_frame
		var shown := scroll.get_global_rect().grow(panel.get_node("SafeArea").scale.y + 1)
		check(fields.page == "display" and fields.selected == fields.page_rows()[-1]
				and shown.encloses(focus().get_global_rect()), "%s after a turn: %s %s" % [window, fields.page, focus()])
		panel.show_page(Fields.SESSION)
		panel.close()
		await open(attempt)
		check(fields.page == Fields.SESSION and focus() == panel.get_node("%Resume"),
				"%s Session again, where no button can be used: %s" % [window, focus()])
		attempt.profile.choices = {"revision": 1, "actions": ["go"], "seats": []}
		panel.close()
		await open(attempt)
		check(fields.page == Fields.SESSION and focus() == fields._actions.go, "%s its button once it can: %s" % [window, focus()])
		# The same host in a new session, as after a lost connection, then another host.
		panel.close()
		panel.unload()
		var next := attempt_for(data)
		next.host = Host.new("https://game.example")
		await open(next)
		check(fields.page == Fields.SESSION, "%s the same host opens where it was" % window)
		panel.close()
		var other := attempt_for(data)
		other.host = Host.new("https://other.example")
		await open(other)
		check(fields.page == fields.first_page(), "%s another host starts at the first page" % window)
		for ended: OfflineAttempt in [attempt, next, other]:
			ended.host.free()
			done(ended)


## Kept rows show what changed while they were closed, and no edit that was dropped.
func kept_edits() -> void:
	await resize(SIZES[0])
	var attempt := attempt_for(short_definitions())
	var fields := await open(attempt)
	var speed: Fields.Row = fields._settings.speed.row
	var stats: Fields.Row = fields._settings.stats.row
	speed._slider.drag_started.emit()
	speed._slider.value = 5
	panel.close()
	check(not speed.pending and not speed._dragging, "closing ends a drag")
	attempt.profile.change("change", {"patch": {"stats": true}}, false)
	panel.refresh()
	check(not (stats.control as Button).button_pressed, "a closed panel is not updated")
	await open(attempt)
	check(fields._settings.speed.row == speed and speed._slider.value == speed._saved
			and speed._value_label.text == speed._format.call(speed._saved), "the number is the saved one again")
	check((stats.control as Button).button_pressed, "opening shows what changed")
	attempt.allowed = false
	panel.close()
	await open(attempt)
	check(not speed._slider.editable and focus() != speed._slider, "opening shows that control was lost")
	done(attempt)


## A session keeps its own place even if the device panel used the list in between.
func device_rows() -> void:
	await resize(SIZES[0])
	var device := Fields.PlayerSettings.new()
	device.session_name = "Alex"
	device.auto_join = false
	device.extra_controls = true
	device.local_prediction = true
	device.keep_screen_on = true
	var data := long_definitions()
	for index: int in 12:
		data.settings.append(setting("more_%d" % index, "bool", "display"))
	var attempt := attempt_for(data)
	attempt.host = Host.new("https://game.example")
	var fields := panel.get_node("%ProfileFields") as Fields
	var scroll := panel.get_node("%ProfileScroll") as ScrollContainer
	panel.open(attempt, device)
	panel.show_page("controls")
	await process_frame
	var player := fields.get_node("SessionName") as Fields.Row
	var name_field := player.control as LineEdit
	name_field.grab_focus()
	check(not name_field.virtual_keyboard_show_on_focus, "the focus alone shows no keyboard over the settings")
	name_field.select()
	panel._accept()
	check(not name_field.has_selection() and name_field.is_editing() and name_field.has_focus(),
			"accepting a field that has the focus starts its editing, and the keyboard, again")
	name_field.text = "Editing"
	panel.refresh()
	check(name_field.text == "Editing", "a host update leaves the draft name alone")
	panel.close()
	device.session_name = "Sam"
	device.auto_join = true
	device.extra_controls = false
	device.keep_screen_on = false
	panel.open(attempt, device)
	await process_frame
	check(fields.get_node("SessionName") == player and name_field.text == "Sam"
			and player.title.text == "Player name", "a kept row shows the current player name")
	check(fields.get_node("AutoJoin").control.button_pressed and not fields.get_node("KeepScreenOn").control.button_pressed,
			"kept switches show the current device choices")
	check(not fields.get_node("ExtraControls").control.button_pressed
			and fields.get_node("LocalPrediction").control.disabled, "the current layer sets prediction availability")
	panel.show_page("display")
	await process_frame
	await process_frame
	var last: Fields.Row = fields.page_rows()[-1]
	last.focus_target().grab_focus()
	await process_frame
	var at := scroll.scroll_vertical
	var key := NodePath(last.name)
	check(at > 0 and fields.selected == last, "the session has a scrolled selection")
	panel.close()
	panel.open(null, device)
	await process_frame
	check(fields._settings.is_empty() and Fields.SESSION not in fields.pages() and not fields.has_node(key)
			and fields.page == fields.first_page(), "device settings show no session rows or tabs")
	check(not attempt.view._report_frame.is_valid() and panel._memory._timer.is_stopped(),
			"device settings have no session readings or pending row expiry")
	for window: Vector2i in [SIZES[0], SIZES[1]]:
		if window == SIZES[1]:
			# Make even the short device list scroll.
			panel.theme = THEME.duplicate()
			panel.theme.set_constant("row", "Couch", 200)
		await resize(window)
		panel.show_page("performance")
		await process_frame
		await process_frame
		check(labels_of(fields.page_rows()) == ["Picture resolution", "Moving effects", "Moving particles", "Moving background"],
				"the same motion rows under Performance without a session")
		var device_last: Fields.Row = fields.page_rows()[-1]
		device_last.focus_target().grab_focus()
		scroll.ensure_control_visible(device_last)
		await process_frame
		var row := NodePath(device_last.name)
		var position := scroll.scroll_vertical
		if window == SIZES[1]:
			check(position > 0, "a scrolled device page")
		for reopening: int in 2:
			panel.close()
			if reopening == 1:
				panel.unload()
			panel.open(null, device)
			await process_frame
			await process_frame
			await process_frame
			check(fields.page == "performance" and fields.selected == fields.get_node(row)
					and focus() == fields.selected.focus_target() and scroll.scroll_vertical == position,
					"%s device reopening %d restores Performance, %s and scroll %d" % [window, reopening, row, position])
	panel.close()
	panel.theme = THEME
	await resize(SIZES[0])
	panel.open(attempt, device)
	await process_frame
	await process_frame
	await process_frame
	check(fields.page == "display" and scroll.scroll_vertical == at and fields.selected == fields.get_node(key)
			and focus() == fields.selected.focus_target(), "the session returns to its section, row and scroll")
	attempt.host.free()
	done(attempt)


func size_change() -> void:
	await resize(SIZES[2])
	var attempt := attempt_for(long_definitions())
	var fields := await open(attempt)
	panel.show_page(fields.first_page())
	var row: Fields.Row
	for candidate: Fields.Row in fields.page_rows():
		if candidate.title.text == "Stats":
			row = candidate
	if row == null:
		panel.show_page("display")
		row = fields.page_rows()[0]
	row.focus_target().grab_focus()
	var target := focus()
	check(fields.selected == row, "focusing a control selects its row")
	for window: Vector2i in [SIZES[0], SIZES[2], SIZES[1]]:
		await resize(window)
		check(fields.selected == row and row.is_visible_in_tree() and focus() == target,
				"%s keeps selection and focus: %s" % [window, focus()])
	check(Array(fields.pages()).size() == 4 and fields.page == "display", "the selection's category")
	var resume: Button = panel.get_node("%Resume")
	resume.grab_focus()
	await resize(SIZES[2])
	check(focus() == resume, "resume keeps focus when it moves to the sheet")
	done(attempt)


func no_settings() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	data.settings = []
	data.presets = []
	var attempt := attempt_for(data)
	var fields := await open(attempt)
	check(Array(fields.pages()) == [Fields.SESSION] and fields.page == Fields.SESSION
			and focus() == panel.get_node("%Resume"), "no settings opens on Session")
	done(attempt)


func motion_rows() -> void:
	await resize(SIZES[0])
	for definitions: Variant in [null, short_definitions()]:
		var attempt := attempt_for(definitions, false)
		attempt.host = Host.new("https://game.example")
		for shaders: bool in [false, true]:
			attempt.host.host_shaders = shaders
			var fields := await open(attempt)
			if "performance" in fields.pages():
				panel.show_page("performance")
			else:
				check(fields.get_child(0).get("text") == "Performance", "Performance heads a combined page")
			var expected := ["Moving particles", "Moving background"]
			if shaders:
				expected.push_front("Moving effects")
			expected.push_front("Picture resolution")
			var rows := fields.page_rows()
			var labels := labels_of(rows)
			var start := labels.find(expected[0])
			check(start >= 0 and labels.slice(start, start + expected.size()) == expected
					and fields.has_node("MovingEffects") == shaders,
					"motion rows in order with shaders %s: %s" % [shaders, labels])
			if start >= 0 and start + expected.size() <= rows.size():
				rows[start].focus_target().grab_focus()
				for index: int in expected.size():
					var row: Fields.Row = rows[start + index]
					if index > 0:
						tap(JOY_BUTTON_DPAD_DOWN)
					check(row_name() == expected[index] and row.group == "performance"
							and row.affects == Kinds.DEVICE and row.applies == "live",
							"gamepad reaches %s under Performance" % expected[index])
					if index == 0:
						check(row._labels == PackedStringArray(["100%", "75%", "50%"])
								and row._buttons[0].button_pressed and not row._buttons[2].disabled,
								"all resolutions are available without control of the host")
					else:
						var toggle := row.control as Button
						check(toggle.button_pressed and not toggle.disabled,
								"%s defaults on, also without control of the host" % expected[index])
			panel.close()
			if shaders:
				var record := func(on: bool) -> void:
					attempt.host.static_shaders = not on
					panel.refresh()
				panel.change_moving_effects.connect(record)
				var kept := fields.get_node("MovingParticles") as Fields.Row
				var resolution := fields.get_node("PictureResolution") as Fields.Row
				attempt.host.picture_resolution = 0.75
				attempt.host.static_particles = true
				attempt.host.static_background = true
				await open(attempt)
				check(fields.get_node("MovingParticles") == kept and not (kept.control as Button).button_pressed
						and not fields.get_node("MovingBackground").control.button_pressed,
						"kept motion switches refresh on reopening")
				check(fields.get_node("PictureResolution") == resolution and resolution._buttons[1].button_pressed,
						"kept picture resolution refreshes on reopening")
				var toggle := fields.get_node("MovingEffects").control as Button
				for on: bool in [false, true]:
					toggle.button_pressed = on
					check(attempt.host.static_shaders != on and toggle.button_pressed == on
							and attempt.host.static_particles and attempt.host.static_background,
							"switching effects leaves the other choices alone")
				panel.change_moving_effects.disconnect(record)
				panel.close()
		attempt.host.free()
		done(attempt)


## A start that never settles, as after a crash, costs one session its shaders.
func shader_guard() -> void:
	var origin := "http://127.0.0.1:9"
	var guard := ShaderGuard.new()
	check(not guard.refuses(origin) and not guard.refuses(""), "nothing to refuse at first")
	guard.starting(origin)
	guard.settled()
	guard = ShaderGuard.new()
	check(not guard.refuses(origin), "a start that settled refuses nothing")
	guard.starting(origin)
	guard = ShaderGuard.new()
	check(guard.refuses(origin) and not guard.refuses("http://127.0.0.1:8"), "refuses the host it ended with")
	check(not ShaderGuard.new().refuses(origin), "only the next start refuses")
	guard.session_over()
	check(guard.refuses(origin), "a failed connection does not use the refusal up")
	guard.played()
	guard.session_over()
	check(not guard.refuses(origin), "a played session does")

	guard.starting(origin)
	var entry := EntryScene.instantiate()
	entry.announcements.port = 0
	root.add_child(entry)
	entry._connect_host(origin, "Example")
	var warning: Label = entry.get_node("%ConnectingWarning")
	check(entry._host.shaders_refused and warning.visible and entry.SHADERS_REFUSED in warning.text
			and "Unencrypted" in warning.text, "says so while connecting: %s" % warning.text)
	# Nothing listens there, so the screen comes back by itself.
	while entry._host != null:
		await process_frame
	entry._connect_host("http://127.0.0.1:8", "Other")
	check(not entry._host.shaders_refused and warning.text == "Unencrypted local connection", "other hosts are not affected")
	# Nothing listens there, so the screen comes back by itself.
	while entry._host != null:
		await process_frame

	# Pictures have to last before the shaders count as working; closing the view also settles them.
	for closed: bool in [false, true]:
		entry._attempt = attempt_for(null)
		var view: Node = entry._attempt.view
		entry._guard.starting(origin)
		entry._submitted()
		check(FileAccess.file_exists(ShaderGuard.PATH), "the first picture is not enough")
		if closed:
			entry._drop_attempt()
		else:
			await create_timer(ShaderGuard.SETTLE_SECONDS + 0.5).timeout
		check(not FileAccess.file_exists(ShaderGuard.PATH), "settled, closed %s" % closed)
		entry._drop_attempt()
		view.free()
	entry._guard.starting(origin)
	entry.free()
	check(not FileAccess.file_exists(ShaderGuard.PATH), "quitting settles")

	var attempt := attempt_for(null)
	attempt.host = Host.new(origin)
	attempt.host.shaders_refused = true
	var fields := await open(attempt)
	var row := fields.get_node("MovingEffects") as Fields.Row
	check(row.title.text == "Moving effects" and (row.control as Button).disabled
			and not (row.control as Button).button_pressed and "closed" in row.help, "the panel explains it")
	for key: String in ["MovingParticles", "MovingBackground"]:
		var other := fields.get_node_or_null(key) as Fields.Row
		check(other != null and not (other.control as Button).disabled and other.applies == "live",
				"the shader guard leaves %s usable" % key)
	attempt.host.free()
	done(attempt)


func live_view() -> void:
	var attempt := attempt_for(null)
	attempt.values = {"refreshRate": 60}
	var fields := await open(attempt)
	var rows := fields.page_rows()
	check(labels_of(rows) == ["Frame limit"] and rows[0].mark == null
			and rows[0].affects == Kinds.SEAT, "live view has one row")
	var rate30: Button = panel.get_node("%Rate30")
	var rate60: Button = panel.get_node("%Rate60")
	check(rate30.text == "30 FPS" and rate60.button_pressed and not rate30.button_pressed
			and focus() == rate60, "live view shows the host's rate")
	var chosen := []
	var record := func(rate: int) -> void: chosen.append(rate)
	panel.change_rate.connect(record)
	rate60.pressed.emit()
	check(chosen.is_empty() and not panel.confirmation.visible, "the current rate asks for nothing")
	rate30.pressed.emit()
	check(chosen == [30] and not panel.confirmation.visible and rate60.button_pressed,
			"30 FPS is sent at once and shown when the host reports it: %s" % [chosen])
	attempt.values = {"refreshRate": 30}
	panel.refresh()
	check(rate30.button_pressed and not rate60.button_pressed, "the host's 30 FPS")
	rate60.pressed.emit()
	check(chosen == [30, 60] and not panel.confirmation.visible, "60 FPS is sent at once")
	attempt.allowed = false
	panel.refresh()
	rate60.pressed.emit()
	check(rate30.disabled and rate60.disabled and chosen == [30, 60] and panel.get_node("%Banner").visible,
			"no frame limit without control")
	panel.change_rate.disconnect(record)
	done(attempt)
	attempt = attempt_for(null, false)
	await open(attempt)
	check(focus() == panel.get_node("%Resume"), "a view-only live view opens on Resume")
	done(attempt)


func view_only() -> void:
	var attempt := attempt_for(short_definitions(), false)
	var fields := await open(attempt)
	check(panel.get_node("%Access").text == "View only" and panel.get_node("%Banner").visible
			and panel.get_node("%Banner").text == "View only. The host has not given you control.",
			"view only is said above the list")
	var banner: Control = panel.get_node("%Banner")
	var scroll: Control = panel.get_node("%ProfileScroll")
	check(banner.size.y > 1 and banner.get_global_rect().end.y <= scroll.get_global_rect().position.y + 1,
			"the banner is above the list: %s %s" % [banner.get_global_rect(), scroll.get_global_rect()])
	var rows := fields.page_rows()
	check(labels_of(rows) == ["Preset", "Speed", "Pacing", "Stats", "Effects"]
			and fields.selected == rows[2] and rows[2].is_ancestor_of(focus()),
			"the first device setting has the focus: %s" % focus())
	done(attempt)
	var data := short_definitions()
	data.settings = [setting("speed", "range", "performance", "host")]
	attempt = attempt_for(data, false)
	await open(attempt)
	check(focus() == panel.get_node("%Resume"), "nothing enabled leaves focus on Resume")
	done(attempt)


## Two settings of this device, two of the host and one of the web, with presets
## of every mix.
func access_definitions() -> Dictionary:
	var data := short_definitions()
	data.settings = [
		setting("speed", "range", "performance", "host"),
		setting("tenth", "range", "performance", "host", {"min": 0, "max": 1, "step": 0.1, "default": 0.3}),
		setting("stats", "bool", "display"),
		setting("web_host", "bool", "display", "host", {"platforms": ["web"]}),
	]
	data.presets = [
		{"id": "mine", "label": "Mine", "values": {"stats": true}},
		{"id": "theirs", "label": "Theirs", "values": {"speed": 7}},
		{"id": "mixed", "label": "Mixed", "values": {"speed": 3, "stats": false}},
		{"id": "native", "label": "Native", "values": {"stats": false, "web_host": true}},
		{"id": "near", "label": "Near", "values": {"tenth": 0.1 + 0.2}},
		{"id": "kept", "label": "Kept", "values": {"speed": 3, "stats": true}},
	]
	return data


## Only a profile with a session minor may name the seat scope.
func seat_definitions() -> Dictionary:
	var data := short_definitions()
	data.settings = [
		setting("speed", "range", "performance", "host"),
		setting("stats", "bool", "display"),
		setting("rate", "range", "readability", "seat"),
		setting("freeze", "bool", "readability", "seat"),
	]
	data.presets = [
		{"id": "calm", "label": "Calm", "values": {"freeze": true}},
		{"id": "mixed", "label": "Mixed", "values": {"speed": 3, "freeze": false}},
	]
	return data


func access_attempt(allowed := true, definitions := access_definitions(), minor := 0) -> OfflineAttempt:
	var attempt := OfflineAttempt.new()
	attempt.view = View.new({} as Dictionary[String, String])
	attempt.allowed = allowed
	var profile := Profile.new()
	root.add_child(profile)
	check(profile.start(1, JSON.stringify(definitions, "", false, true).to_utf8_buffer(), false, minor),
			"access profile starts")
	profile.access(allowed)
	attempt.profile = profile
	return attempt


func set_access(attempt: OfflineAttempt, allowed: bool) -> void:
	attempt.allowed = allowed
	attempt.profile.access(allowed)
	panel.refresh()


## What a row does when the player changes it.
func edit(fields: Fields, key: String, value: Variant) -> void:
	fields.edit.emit("change", {"patch": {key: value}})


func preset(fields: Fields, id: String) -> void:
	fields.edit.emit("apply_preset", {"id": id})


func saved(attempt: OfflineAttempt) -> Array:
	return [attempt.profile.state.saved.speed, attempt.profile.state.saved.stats]


func sent_values(attempt: OfflineAttempt) -> Array:
	return attempt.events.map(func(data: Dictionary) -> Dictionary: return data.values)


func access_rules() -> void:
	await resize(SIZES[0])
	var attempt := access_attempt()
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	edit(fields, "stats", true)
	check(saved(attempt) == [2, true] and not dialog.visible and attempt.events.is_empty(),
			"a device edit applies at once: %s" % [saved(attempt)])
	edit(fields, "speed", 4)
	check(saved(attempt) == [2, true] and dialog.visible, "a host edit asks")
	dialog.get_ok_button().pressed.emit()
	check(saved(attempt) == [4, true] and sent_values(attempt) == [{"speed": 4}], "then is sent")
	preset(fields, "mixed")
	dialog.get_ok_button().pressed.emit()
	check(saved(attempt) == [3, false] and sent_values(attempt) == [{"speed": 4}, {"speed": 3}],
			"a mixed preset changes both and sends the host's: %s" % [sent_values(attempt)])

	set_access(attempt, false)
	var rows := fields.page_rows()
	var switches: Array = rows.filter(func(row: Fields.Row) -> bool: return row.title.text == "Stats")
	check((switches[0].control as Button).disabled == false
			and not (rows[1].control.get_child(1) as HSlider).editable, "only device settings stay enabled")
	attempt.events.clear()
	(switches[0].control as Button).button_pressed = true
	check(saved(attempt) == [3, true] and attempt.events.is_empty(), "a device edit without control")
	edit(fields, "speed", 8)
	check(saved(attempt) == [3, true] and not dialog.visible and attempt.events.is_empty(),
			"a host edit is refused without control")
	preset(fields, "mixed")
	check(saved(attempt) == [3, true] and not dialog.visible and attempt.events.is_empty(),
			"a mixed preset is refused as a whole")
	check(attempt.profile.change("change", {"patch": {"speed": 8}}, true).is_empty()
			and attempt.profile.change("apply_preset", {"id": "mixed"}, true).is_empty()
			and saved(attempt) == [3, true], "the profile refuses them too")
	preset(fields, "native")
	check(saved(attempt) == [3, false] and attempt.events.is_empty(),
			"another platform's host setting does not count: %s" % [saved(attempt)])
	preset(fields, "mine")
	check(saved(attempt) == [3, true], "a device preset without control")
	done(attempt)


## A record refreshes an open panel, also under an open question.
func host_reports() -> void:
	await resize(SIZES[0])
	var attempt := access_attempt(true, seat_definitions(), 1)
	var profile: Profile = attempt.profile
	var plain := {"speed": 2, "rate": 2, "freeze": false}
	profile.host_settings(plain.merged({"rate": 7}, true), ["freeze"])
	var fields := await open(attempt)
	var titles := func() -> Array:
		return labels_of(fields.page_rows())
	check(titles.call() == ["Preset", "Speed", "Stats", "Rate"] and profile.state.saved.rate == 7,
			"a record from before the panel is shown: %s" % [titles.call()])
	profile.host_settings(plain, [])
	panel.refresh()
	check(titles.call() == ["Preset", "Speed", "Stats", "Rate", "Freeze"],
			"an unavailable setting comes back: %s" % [titles.call()])
	var freeze: Fields.Row = fields.page_rows().back()
	freeze.focus_target().grab_focus()
	profile.host_settings(plain, ["freeze"])
	panel.refresh()
	check(titles.call() == ["Preset", "Speed", "Stats", "Rate"] and focus() != null
			and panel.is_ancestor_of(focus()) and focus().is_visible_in_tree(),
			"a setting goes from an open panel and the focus stays in it: %s" % [focus()])

	var dialog: CanvasLayer = panel.confirmation
	profile.host_settings(plain, [])
	panel.refresh()
	edit(fields, "speed", 4)
	check(dialog.visible and attempt.events.is_empty(), "a host edit asks")
	profile.host_settings(plain, ["speed"])
	panel.refresh()
	check(not dialog.visible and profile.state.saved.speed == 2 and attempt.events.is_empty(),
			"a question about a setting that goes is dropped")
	profile.host_settings(plain, [])
	panel.refresh()
	preset(fields, "mixed")
	check(dialog.details == PackedStringArray(["Speed: 2 → 3"]), "a preset asks: %s" % [dialog.details])
	profile.host_settings(plain.merged({"freeze": true}, true), ["speed"])
	panel.refresh()
	check(not dialog.visible and not profile.state.saved.freeze and profile.state.saved.speed == 2
			and sent_values(attempt) == [{"freeze": false}],
			"the rest of a preset is applied, without the unavailable: %s" % [sent_values(attempt)])
	done(attempt)


func shared_screen_line() -> void:
	for window: Vector2i in SIZES:
		await resize(window)
		for definitions: Variant in [seat_definitions(), null]:
			var attempt: OfflineAttempt = attempt_for(null) if definitions == null \
					else access_attempt(true, definitions, 1)
			attempt.shared_screen = true
			await open(attempt)
			var line: Label = panel.get_node("%SharedScreen")
			var scroll: Control = panel.get_node("%ProfileScroll")
			check(line.visible and line.text == "Your settings also change the shared screen."
					and line.size.y > 1
					and line.get_global_rect().end.y <= scroll.get_global_rect().position.y + 1,
					"the shared screen is said above the list at %s: %s %s" % [window, line.get_global_rect(),
					scroll.get_global_rect()])
			attempt.shared_screen = false
			panel.refresh()
			check(not line.visible, "and goes")
			done(attempt)


func received_values() -> void:
	var attempt := access_attempt()
	attempt.profile.acknowledge({"speed": 5, "stats": true, "refreshRate": 30})
	check(saved(attempt) == [5, false], "the host sets its own setting only: %s" % [saved(attempt)])
	attempt.profile.access(false)
	attempt.profile.acknowledge({"speed": 6, "stats": true})
	check(saved(attempt) == [5, false], "nothing from the host without control: %s" % [saved(attempt)])
	attempt.profile.shutdown()
	attempt.profile.free()
	attempt.view.free()
	attempt.free()


func seat_rules() -> void:
	await resize(SIZES[0])
	var old := Profile.new()
	root.add_child(old)
	check(not old.start(1, JSON.stringify(seat_definitions()).to_utf8_buffer()),
			"a seat scope is refused without a minor")
	old.shutdown()
	old.free()

	var attempt := access_attempt(true, seat_definitions(), 1)
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	var rows: Array = fields.find_children("*", "", true, false).filter(func(node: Node) -> bool:
		return node is Fields.Row and node.title.text in ["Rate", "Freeze"])
	check(rows.size() == 2 and rows.all(func(row: Fields.Row) -> bool:
		return row.group == "readability" and row.affects == Kinds.SEAT and row.mark == null),
			"seat rows are unmarked readability rows: %s" % [labels_of(rows)])

	edit(fields, "rate", 4)
	var values: Dictionary = attempt.profile.state.saved
	check(not dialog.visible and values.rate == 4 and sent_values(attempt) == [{"rate": 4}],
			"a seat edit sends one record and asks nothing: %s" % [sent_values(attempt)])
	attempt.events.clear()
	preset(fields, "calm")
	values = attempt.profile.state.saved
	check(not dialog.visible and values.freeze and sent_values(attempt) == [{"freeze": true}],
			"a seat preset asks nothing: %s" % [sent_values(attempt)])
	attempt.events.clear()
	preset(fields, "mixed")
	check(dialog.visible and dialog.details == PackedStringArray(["Speed: 2 → 3"]) and attempt.events.is_empty(),
			"a preset with seat and host keys asks: %s" % [dialog.details])
	dialog.get_ok_button().pressed.emit()
	values = attempt.profile.state.saved
	check(values.speed == 3 and not values.freeze and sent_values(attempt) == [{"speed": 3, "freeze": false}],
			"then sends both: %s" % [sent_values(attempt)])

	edit(fields, "stats", true)
	attempt.profile.acknowledge({"rate": 6, "stats": false})
	panel.refresh()
	values = attempt.profile.state.saved
	var slider: HSlider = null
	for row: Fields.Row in rows:
		if row.title.text == "Rate":
			slider = row.control.get_child(1) as HSlider
	check(values.rate == 6 and slider != null and slider.value == 5,
			"the host's seat value wins over the edit: %s" % [values.rate])
	check(values.stats, "a device setting keeps its value when the host answers")

	set_access(attempt, false)
	attempt.events.clear()
	edit(fields, "rate", 2)
	preset(fields, "calm")
	values = attempt.profile.state.saved
	check(values.rate == 6 and not values.freeze and not dialog.visible and attempt.events.is_empty(),
			"a seat edit and preset are refused without control")
	check(attempt.profile.change("change", {"patch": {"rate": 2}}, true).is_empty()
			and attempt.profile.change("apply_preset", {"id": "calm"}, true).is_empty(),
			"the profile refuses them too")
	done(attempt)


func asking() -> void:
	var attempt := access_attempt()
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	edit(fields, "speed", 3)
	check(dialog.visible and dialog.message == "Change this for all seats?"
			and dialog.details == PackedStringArray(["Speed: 2 → 3"])
			and dialog.get_ok_button().text == "Change"
			and root.gui_get_focus_owner() == dialog.get_cancel_button(),
			"the dialog lists the change and Cancel has the focus: %s" % [dialog.details])
	await process_frame
	await process_frame
	check(dialog.get_node("%Changes").get_visible_line_count() == 1
			and dialog.get_node("%ChangeScroll").size.y >= dialog.get_node("%Changes").size.y - 1,
			"the change is drawn: %s" % dialog.get_node("%ChangeScroll").size)
	dialog.get_cancel_button().pressed.emit()
	check(saved(attempt) == [2, false] and attempt.events.is_empty(), "Cancel changes nothing")

	preset(fields, "mixed")
	check(dialog.details == PackedStringArray(["Speed: 2 → 3"]), "only All seats values are listed")
	dialog.get_cancel_button().pressed.emit()

	# The All seats value of "kept" already matches after this.
	edit(fields, "speed", 3)
	dialog.get_ok_button().pressed.emit()
	attempt.events.clear()
	preset(fields, "kept")
	check(not dialog.visible and saved(attempt) == [3, true] and attempt.events.is_empty(),
			"a preset whose All seats value matches asks nothing: %s" % [saved(attempt)])

	preset(fields, "near")
	check(not dialog.visible and "near" in attempt.profile.state.preset_ids,
			"a value one rounding step away is the same tick: %s" % [attempt.profile.state.preset_ids])

	edit(fields, "speed", 6)
	check(dialog.visible, "asks again")
	set_access(attempt, false)
	check(not dialog.visible, "losing control closes the dialog")
	dialog.get_ok_button().pressed.emit()
	check(saved(attempt) == [3, true] and attempt.events.is_empty(), "nothing changed without control")
	set_access(attempt, true)
	panel.ask_leave()
	set_access(attempt, false)
	check(dialog.visible and dialog.message == "Leave this session?" and dialog.details.is_empty(),
			"Leave keeps its own question")
	dialog.dismiss()
	done(attempt)


## After Cancel or Change the focus is back on the control that asked.
func focus_returns() -> void:
	var attempt := access_attempt()
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	var rows := fields.page_rows()
	var presets: Array = rows[0].control.find_children("*", "Button", false, false)
	var next: Button = rows[0].control.get_node("Next") if presets.size() == 2 else null
	check(next != null, "six presets are a stepper")
	var slider: HSlider = rows[1].focus_target()
	for answer: Button in [dialog.get_cancel_button(), dialog.get_ok_button()]:
		next.grab_focus()
		while not dialog.visible and not next.disabled:
			next.pressed.emit()
		check(dialog.visible, "a preset of the host asks")
		answer.pressed.emit()
		var expected: Control = next if not next.disabled else rows[0].focus_target()
		check(focus() == expected, "%s returns to the stepper: %s" % [answer.text, focus()])
		# Leaving the row applies its number, so the dialog opens with the focus elsewhere.
		slider.grab_focus()
		key(KEY_RIGHT)
		rows[3].focus_target().grab_focus()
		await process_frame
		check(dialog.visible, "leaving the row asks")
		answer.pressed.emit()
		check(focus() == slider and fields.selected == rows[1], "%s returns to the slider: %s" % [answer.text, focus()])
	slider.grab_focus()
	key(KEY_RIGHT)
	key(KEY_ENTER)
	check(dialog.visible, "asks before control is lost")
	set_access(attempt, false)
	check(not dialog.visible and focus() != null and panel.is_ancestor_of(focus()) and focus() != slider,
			"without control the focus goes to a control that can be used: %s" % focus())
	set_access(attempt, true)
	panel.show_page(Fields.SESSION)
	var leave: Button = panel.get_node("%Leave")
	leave.grab_focus()
	leave.pressed.emit()
	check(dialog.visible, "Leave asks")
	dialog.get_cancel_button().pressed.emit()
	check(focus() == leave, "Cancel returns to Leave: %s" % focus())
	done(attempt)


## With several presets matching, the stepper still reaches the last one.
func several_match() -> void:
	var attempt := access_attempt()
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	var row: Fields.Row = fields.page_rows()[0]
	var next: Button = row.control.get_node("Next")
	var seen := []
	for i: int in 12:
		if next.disabled:
			break
		next.pressed.emit()
		if dialog.visible:
			dialog.get_ok_button().pressed.emit()
		seen.append((row.control.get_child(1) as Label).text)
	check(next.disabled and seen.back() == "Kept" and seen.size() <= 6, "the stepper reaches the end: %s" % [seen])
	done(attempt)


func preset_availability() -> void:
	var data := access_definitions()
	data.presets = data.presets.slice(0, 3)
	var attempt := attempt_for(data, false)
	var fields := await open(attempt)
	var row: Fields.Row = fields.page_rows()[0]
	var buttons: Array = row.control.find_children("*", "Button", false, false)
	check(buttons.map(func(button: Button) -> bool: return button.disabled) == [false, true, true],
			"only the device preset can be used without control")
	done(attempt)
	attempt = access_attempt(false)
	fields = await open(attempt)
	row = fields.page_rows()[0]
	var next: Button = row.control.get_node("Next")
	var previous: Button = row.control.get_node("Previous")
	# "native" matches at first; "mine" is the only device preset before it.
	check(next.disabled and not previous.disabled, "no device preset after the current one")
	previous.pressed.emit()
	check(saved(attempt) == [2, true] and previous.disabled and not next.disabled and attempt.events.is_empty(),
			"the stepper passes back over the host's presets: %s" % [attempt.profile.state.preset_ids])
	next.pressed.emit()
	check(saved(attempt) == [2, false], "and forwards over them: %s" % [attempt.profile.state.preset_ids])
	done(attempt)


## Access, the kind shown and the timing count only what a preset does now.
func unavailable_presets() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	# The host setting is hidden through its parent, so that a record which makes
	# it unavailable changes nothing else that the panel reads.
	data.settings = [setting("stats", "bool", "display"), setting("gate", "bool", "display"),
			setting("speed", "range", "performance", "host",
					{"applies": "reconnect", "visibleWhen": {"key": "gate", "equals": true}})]
	data.presets = [{"id": "both", "label": "Both", "values": {"stats": true, "speed": 7}},
			{"id": "far", "label": "Far", "values": {"speed": 7}}]
	var attempt := access_attempt(false, data, 1)
	var profile: Profile = attempt.profile
	profile.host_settings({"speed": 2}, [])
	var fields := await open(attempt)
	var row: Fields.Row = fields.page_rows()[0]
	var buttons: Array = row.control.find_children("*", "Button", false, false)
	var disabled := func() -> Array:
		return buttons.map(func(button: Button) -> bool: return button.disabled)
	check(disabled.call() == [true, true], "a host setting keeps both presets from a viewer")
	var before := profile.state.duplicate(true)
	profile.host_settings({"speed": 2}, ["speed"])
	panel.refresh()
	check(profile.state == before and disabled.call() == [false, true],
			"a viewer may apply what is left of the first, nothing is left of the second: %s" % [disabled.call()])
	(buttons[0] as Button).grab_focus()
	check(not row.mark.visible and help_line() == "This device. Takes effect now.",
			"the preset is named for what is left of it: %s" % help_line())
	(buttons[1] as Button).grab_focus()
	check(not row.mark.visible and help_line().is_empty(), "nothing is left to say: %s" % help_line())
	check(profile.change("apply_preset", {"id": "far"}, false).get("ok", false), "nothing left is accepted")
	(buttons[0] as Button).pressed.emit()
	check(profile.state.saved.stats and profile.state.saved.speed == 2 and attempt.events.is_empty()
			and not panel.confirmation.visible, "and applied to this device alone: %s" % [profile.state.saved])
	profile.host_settings({"speed": 2}, [])
	panel.refresh()
	check(disabled.call() == [true, true] and profile.change("apply_preset", {"id": "both"}, true).is_empty(),
			"the setting comes back and keeps a viewer out: %s" % [disabled.call()])
	set_access(attempt, true)
	(buttons[0] as Button).grab_focus()
	check(row.mark.visible and help_line() == "All seats. Reconnects the stream.",
			"and names All seats again: %s" % help_line())
	done(attempt)


## The stepper passes over a preset with nothing left to do, both ways.
func empty_preset() -> void:
	var data := short_definitions()
	data.settings = [setting("rate", "range", "performance"), setting("freeze", "bool", "display", "host")]
	data.presets = [{"id": "one", "label": "One", "values": {"rate": 1}},
			{"id": "still", "label": "Still", "values": {"freeze": true}},
			{"id": "two", "label": "Two", "values": {"rate": 2}}, {"id": "three", "label": "Three", "values": {"rate": 3}}]
	var attempt := access_attempt(true, data, 1)
	var profile: Profile = attempt.profile
	profile.host_settings({"freeze": false}, ["freeze"])
	profile.change("change", {"patch": {"rate": 1}}, true)
	var fields := await open(attempt)
	var row: Fields.Row = fields.page_rows()[0]
	var next: Button = row.control.get_node("Next")
	var previous: Button = row.control.get_node("Previous")
	var press := func(button: Button) -> float:
		button.pressed.emit()
		if panel.confirmation.visible:
			panel.confirmation.get_ok_button().pressed.emit()
		return profile.state.saved.rate
	check([press.call(next), press.call(next)] == [2.0, 3.0] and next.disabled,
			"forwards over the empty preset: %s" % [profile.state.saved])
	check([press.call(previous), press.call(previous)] == [2.0, 1.0] and previous.disabled,
			"and back over it: %s" % [profile.state.saved])
	done(attempt)


func updates_keep_focus() -> void:
	var attempt := access_attempt()
	var fields := await open(attempt)
	var row: Fields.Row = fields.page_rows()[3]
	row.focus_target().grab_focus()
	var target := focus()
	attempt.profile.choices = {"revision": 2, "actions": ["go"], "seats": ["02"]}
	panel.refresh()
	attempt.profile.acknowledge({"speed": 5})
	panel.refresh()
	check(focus() == target and row.focus_target() == target and fields.selected == row,
			"a revision and an update keep the focus: %s" % focus())
	set_access(attempt, false)
	check(focus() == target, "a device control keeps the focus without control")
	done(attempt)


func help_strip() -> void:
	for window: Vector2i in SIZES:
		await resize(window)
		var data := short_definitions()
		data.settings[0].help = "Limits how many times per second the game updates."
		data.settings[1].applies = "reconnect"
		data.settings[1].help = "[b]Fast [color=red]"
		data.settings[3].applies = "session"
		# The core allows 200 characters.
		data.settings[4].help = "Long help text. ".repeat(20).left(200)
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		var text: RichTextLabel = panel.get_node("%HelpText")
		var scroll: ScrollContainer = panel.get_node("%HelpScroll")
		var strip: Control = panel.get_node("%Help")
		var rows := fields.page_rows()
		var expected := {
			1: "All seats. Limits how many times per second the game updates. Takes effect now.",
			2: "This device. [b]Fast [color=red]. Reconnects the stream.",
			3: "This device. Takes effect next session.",
		}
		for index: int in expected:
			fields.select(rows[index])
			await process_frame
			await process_frame
			check(text.get_parsed_text() == expected[index], "%s help: %s" % [window, text.get_parsed_text()])
		var two: float = text.get_theme_font("normal_font").get_height(
				text.get_theme_font_size("normal_font_size")) * 2
		fields.select(rows[1])
		check(text.text.begins_with("[color=#%s]All seats.[/color] " % text.get_theme_color("all_seats", "Couch")
				.to_html(false)), "%s All seats in its colour: %s" % [window, text.text])
		fields.select(rows[2])
		check(text.text.begins_with("[color=#%s]This device.[/color] " % text.get_theme_color("text", "Couch")
				.to_html(false)) and text.get_theme_color("default_color")
				== text.get_theme_color("muted", "Couch"), "%s the kind in the text colour, the rest muted: %s" % [
					window, text.text])
		await process_frame
		await process_frame
		var short_height := scroll.size.y
		check(short_height >= two and short_height < two + 8 and text.get_line_count() >= 1
				and text.size.y > 1, "%s two lines are reserved: %s" % [window, short_height])
		fields.select(rows[4])
		for i: int in 4:
			await process_frame
		var card: Control = panel.get_node("%Card")
		check(scroll.size.y > short_height + 8 and not scroll.get_v_scroll_bar().visible,
				"%s the strip grows with long help: %s" % [window, scroll.size.y])
		# Longer than any help, to reach the limit.
		text.text = "More words to wrap. ".repeat(100)
		for i: int in 4:
			await process_frame
		check(strip.size.y > card.size.y * 0.25 and strip.size.y <= card.size.y * 0.3 + 1,
				"%s the strip grows to at most 30%%: %s of %s" % [window, strip.size.y, card.size.y])
		var whole := text.get_content_height()
		check(text.get_visible_line_count() == text.get_line_count() and text.size.y >= whole
				and scroll.get_v_scroll_bar().visible and text.size.y > scroll.size.y,
				"%s the rest of the help scrolls: %s in %s" % [window, text.size.y, scroll.size.y])
		var rect := panel.get_node("%ProfileScroll").get_global_rect() as Rect2
		check(rect.grow(1).encloses(rows[4].get_global_rect()),
				"%s the selected row stays in view: %s in %s" % [window, rows[4].get_global_rect(), rect])
		done(attempt)
	var attempt := attempt_for(null)
	await open(attempt)
	check(panel.get_node("%HelpText").get_parsed_text() == "This seat. Takes effect now.", "live view help")
	done(attempt)


## A connection note that appears above the rows must not push the selected row out of
## the list.
func note_keeps_row() -> void:
	await resize(SIZES[0])
	var data := long_definitions()
	for index: int in 6:
		data.settings.append(setting("more_%d" % index, "bool", "display"))
	var attempt := attempt_for(data)
	var fields := await open(attempt)
	panel.show_page("display")
	await process_frame
	var row: Fields.Row = fields.page_rows()[-1]
	row.focus_target().grab_focus()
	await wait(0.2)
	var scroll: ScrollContainer = panel.get_node("%ProfileScroll")
	var inside := func() -> bool: return scroll.get_global_rect().grow(1).encloses(row.get_global_rect())
	check(fields.selected == row and scroll.scroll_vertical > 0 and inside.call(), "the last row is in view")
	attempt.transport.note = "The connection note.\nIts second line."
	panel.refresh()
	await wait(0.2)
	check(panel.get_node("%Transport").is_visible_in_tree() and inside.call(),
			"and stays when a note appears: %s in %s" % [row.get_global_rect(), scroll.get_global_rect()])
	done(attempt)


func session_page() -> void:
	await resize(SIZES[0])
	var attempt := attempt_for(short_definitions())
	var fields := await open(attempt)
	panel.show_page(Fields.SESSION)
	await process_frame
	await process_frame
	var action: Button = fields.get_node("Actions/Action0")
	var leave: Button = panel.get_node("%Leave")
	var area: Rect2 = panel.get_node("%ProfileScroll").get_global_rect()
	check(action.get_global_rect().position.x > area.position.x + 8
			and leave.get_global_rect().end.x < area.end.x - 8, "session buttons stand off the edges")
	var headings := fields.get_children().filter(func(node: Node) -> bool:
		return node is Label and node.visible).map(func(label: Label) -> String: return label.text)
	check(headings == ["Game controls", "Change seat", "No other seats available", "Session"],
			"no seat free: %s" % [headings])
	check(not fields.get_node("Seats/Seat0").is_visible_in_tree() and leave.theme_type_variation == &"CouchDangerButton"
			and leave.visible, "no seat buttons, Leave in danger outline")
	attempt.profile.choices = {"revision": 1, "actions": ["go"], "seats": ["02"]}
	panel.refresh()
	check(fields.get_node("Seats/Seat0").is_visible_in_tree() and not action.disabled
			and fields.get_children().filter(func(node: Node) -> bool:
				return node is Label and node.visible).size() == 3, "a free seat is offered")
	panel.show_page(Fields.SETTINGS)
	await process_frame
	await process_frame
	var row: Control = fields.page_rows()[0]
	check(absf(row.get_global_rect().position.x - area.position.x) < 1 and panel.get_node("%Help").visible,
			"rows reach the edges again")
	done(attempt)
	await many_seats()


## A session can offer more than 30 seats: they fill equal columns, and Leave
## stands under a heading of its own.
func many_seats() -> void:
	for window: Vector2i in SIZES:
		await resize(window)
		var data := short_definitions()
		data.seats = []
		var ids := []
		for index: int in 31:
			ids.append("%02d" % index)
			data.seats.append({"id": ids[-1], "label": "Seat %d" % index})
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		attempt.profile.choices = {"revision": 1, "actions": ["go"], "seats": ids}
		panel.refresh()
		panel.show_page(Fields.SESSION)
		for i: int in 4:
			await process_frame
		var grid: GridContainer = fields.get_node("Seats")
		var buttons := grid.get_children()
		var gap := grid.get_theme_constant("h_separation")
		var columns := floori((grid.size.x + gap) / (120.0 + gap))
		check(columns > 1 and grid.columns == columns, "%s %d columns in %s, not %d" % [
				window, columns, grid.size.x, grid.columns])
		var widths := buttons.map(func(button: Button) -> float: return button.size.x)
		check(widths.min() >= 120 and widths.max() - widths.min() <= 1,
				"%s equal columns of 120 units or more: %s to %s" % [window, widths.min(), widths.max()])
		check(buttons.all(func(button: Button) -> bool: return button.size.y >= 44)
				and buttons[1].position.y == buttons[0].position.y
				and buttons[columns].position.y > buttons[0].position.y
				and grid.size.x <= panel.get_node("%ProfileScroll").size.x, "%s the seats wrap into rows" % window)
		# One game button takes one column, not the whole line.
		var action: Button = fields.get_node("Actions/Action0")
		# The grid leaves out the gaps beside its empty columns.
		check(absf(action.size.x - buttons[0].size.x) <= gap, "%s a lone button is one column: %s" % [
				window, action.size.x])
		var heading: Label = fields.get_child(fields.get_child_count() - 1)
		for child: Node in fields.get_children():
			if child is Label and child.text == "Session":
				heading = child
		var leave: Button = panel.get_node("%Leave")
		var space: float = heading.get_global_rect().position.y - grid.get_global_rect().end.y
		var below: float = leave.get_global_rect().position.y - heading.get_global_rect().end.y
		var first: Label = fields.get_children().filter(func(node: Node) -> bool:
			return node is Label and node.text == "Change seat")[0]
		var between: float = first.get_global_rect().position.y - fields.get_node("Actions").get_global_rect().end.y
		check(heading.text == "Session" and heading.visible and absf(space - between) <= 1
				and absf(below - space) <= 1 and heading.size.y >= 32,
				"%s Leave under its heading, spaced as the groups: %s %s %s" % [window, space, below, between])
		done(attempt)


func speed_definitions() -> Dictionary:
	var data := short_definitions()
	data.settings[0].merge({"max": 20}, true)
	data.presets = []
	return data


func key(code: Key) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.pressed = pressed
		root.push_input(event)


func wait(seconds: float) -> void:
	await create_timer(seconds).timeout


## What arrives from the host while the player is busy.
func host_update(attempt: OfflineAttempt, speed: int) -> void:
	attempt.profile.choices = {"revision": speed, "actions": ["go"], "seats": ["02"]}
	panel.refresh()
	attempt.profile.acknowledge({"speed": speed})
	panel.refresh()


func slider_keys() -> void:
	await resize(SIZES[0])
	var attempt := attempt_for(speed_definitions())
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	var edits := []
	var record := func(_method: String, args: Dictionary) -> void: edits.append(args.patch.speed)
	fields.edit.connect(record)
	var slider: HSlider = fields.page_rows()[0].focus_target()
	var number: Label = slider.get_parent().get_child(0)
	slider.grab_focus()
	for i: int in 10:
		key(KEY_RIGHT)
	check(slider.value == 11 and number.text == "12" and edits.is_empty() and not dialog.visible,
			"keys change the number at once: %s %s" % [number.text, edits])
	await wait(0.3)
	host_update(attempt, 3)
	check(slider.value == 11 and number.text == "12" and focus() == slider and edits.is_empty()
			and attempt.profile.state.saved.speed == 3, "an update keeps a number being edited by key")
	await wait(0.6)
	check(edits == [12.0] and dialog.visible and dialog.details == PackedStringArray(["Speed: 3 → 12"]),
			"ten key presses ask once: %s %s" % [edits, dialog.details])
	dialog.get_ok_button().pressed.emit()
	check(sent_values(attempt) == [{"speed": 12.0}], "one request for ten key presses: %s" % [attempt.events])
	await wait(0.7)
	check(edits == [12.0] and attempt.events.size() == 1 and not dialog.visible, "and no more later")

	for accept: InputEvent in [accept_key(), accept_pad()]:
		slider.grab_focus()
		key(KEY_LEFT)
		var count := edits.size()
		root.push_input(accept)
		check(edits.size() == count + 1 and dialog.visible, "%s applies at once" % accept.as_text())
		dialog.get_cancel_button().pressed.emit()
		check(slider.value == 11 and number.text == "12", "a cancelled number goes back: %s" % number.text)

	slider.grab_focus()
	key(KEY_LEFT)
	panel.get_node("%Resume").grab_focus()
	await process_frame
	check(edits.back() == 11.0 and dialog.visible, "leaving the row applies its number: %s" % [edits])
	dialog.dismiss()

	slider.grab_focus()
	key(KEY_LEFT)
	set_access(attempt, false)
	await wait(0.7)
	check(not dialog.visible and number.text == "12" and attempt.profile.state.saved.speed == 12,
			"a waiting number is dropped without control: %s" % number.text)
	fields.edit.disconnect(record)
	done(attempt)


func accept_key() -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = KEY_ENTER
	event.pressed = true
	return event


func accept_pad() -> InputEventJoypadButton:
	var event := InputEventJoypadButton.new()
	event.button_index = JOY_BUTTON_A
	event.pressed = true
	return event


func mouse(at: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = at
	event.global_position = at
	event.pressed = pressed
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	root.push_input(event, true)


func motion(at: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = at
	event.global_position = at
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	root.push_input(event, true)


func slider_drag() -> void:
	var attempt := attempt_for(speed_definitions())
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	var edits := []
	var record := func(_method: String, args: Dictionary) -> void: edits.append(args.patch.speed)
	fields.edit.connect(record)
	var slider: HSlider = fields.page_rows()[0].focus_target()
	var rect := slider.get_global_rect()
	var from := Vector2(rect.position.x + rect.size.x * 0.1, rect.get_center().y)
	var to := Vector2(rect.position.x + rect.size.x * 0.6, rect.get_center().y)
	mouse(from, true)
	motion(to)
	var dragged := slider.value
	check(dragged > 5 and edits.is_empty(), "a drag changes the number only: %s %s" % [dragged, edits])
	await wait(0.7)
	host_update(attempt, 3)
	check(slider.value == dragged and edits.is_empty() and not dialog.visible,
			"an update keeps a number being dragged: %s" % slider.value)
	motion(to + Vector2(rect.size.x * 0.1, 0))
	check(slider.value > dragged, "and the drag goes on")
	dragged = slider.value
	mouse(to + Vector2(rect.size.x * 0.1, 0), false)
	check(edits == [1.0 + dragged] and dialog.visible, "release applies it: %s" % [edits])
	dialog.dismiss()
	check(slider.value == 2 and attempt.profile.state.saved.speed == 3, "and Cancel returns to the host's number: %s" % slider.value)
	fields.edit.disconnect(record)
	done(attempt)


func picture(entry: Node, attempt: OfflineAttempt, size: Vector2i) -> TextureRect:
	var image := TextureRect.new()
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var texture := PlaceholderTexture2D.new()
	texture.size = size
	image.texture = texture
	entry.add_child(image)
	entry.move_child(image, 0)
	image.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	attempt.image = image
	return image


## The top and height of the picture as drawn.
func drawn(image: TextureRect) -> Vector2:
	var texture := image.texture.get_size()
	var height := texture.y * minf(image.size.x / texture.x, image.size.y / texture.y)
	return Vector2(image.position.y + (image.size.y - height) / 2, height)


## Turning a phone from one landscape to the other keeps the window's size. Only
## the cutout changes sides, and the screens must follow it.
func opposite_landscape(entry: Node) -> void:
	entry._hosts.show()
	entry._connecting.show()
	entry._toggle_panel()
	var screen := Vector2(SIZES[0])
	for side: float in [0.0, 0.1, 0.0]:
		Layout.safe_override = Rect2(screen.x * side, 0, screen.x * 0.9, screen.y)
		entry._check_safe_area()
		for name: String in ["Panel", "HostsScreen", "ConnectingView"]:
			var area: Control = entry.get_node(name + "/SafeArea")
			check(absf(area.position.x - screen.x * side) <= 1 and area.size.x * area.scale.x <= screen.x * 0.9 + 1,
					"%s keeps clear of a cutout that changed sides: %s" % [name, area.get_global_rect()])
	Layout.safe_override = Rect2()
	entry._toggle_panel()
	entry._hosts.hide()
	entry._connecting.hide()


func portrait_picture() -> void:
	await resize(SIZES[2])
	panel.hide()
	var entry := EntryScene.instantiate()
	entry.announcements.port = 0
	root.add_child(entry)
	entry._hosts.dismiss()
	entry._hosts.hide()
	# This button is outside the panel, so the limit checks do not reach it.
	check(not (entry.get_node("Settings") as Button).accessibility_name.is_empty(), "name of the Settings button")
	var own := panel
	panel = entry._panel
	var ways := {
		"Resume": func() -> void: panel.get_node("%Resume").pressed.emit(),
		"Close": func() -> void: panel.get_node("%Close").pressed.emit(),
		"system Back": func() -> void: entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST),
		"Escape": func() -> void: key(KEY_ESCAPE),
		"a downgrade": func() -> void: entry._downgraded(),
		"a seat change": func() -> void: entry._way.switch_seat("02"),
		"a disconnect": func() -> void: entry._way.closed("disconnected", ""),
		"Leave": func() -> void:
			panel.ask_leave()
			panel.confirmation.get_ok_button().pressed.emit()
			entry._way.closed("left", ""),
	}
	for way: String in ways:
		var attempt := attempt_for(short_definitions())
		var image := picture(entry, attempt, Vector2i(1920, 1080))
		entry._attempt = attempt
		entry._playing = true
		await process_frame
		var size := image.size
		entry._toggle_panel()
		await process_frame
		await process_frame
		var band: float = panel.get_node("%Card").position.y * panel.get_node("SafeArea").scale.y
		var shown := drawn(image)
		check(panel.visible and shown.y > band and absf(shown.x) <= 1 and image.size == size,
				"%s: a tall picture starts at the top: %s in %s" % [way, shown, band])
		var closed := [false]
		var at_close := func() -> void:
			if not panel.visible:
				closed[0] = image.position == Vector2.ZERO
		panel.visibility_changed.connect(at_close)
		ways[way].call()
		panel.visibility_changed.disconnect(at_close)
		check(not panel.visible and closed[0] and image.position == Vector2.ZERO and image.size == size,
				"%s puts the picture back: %s" % [way, image.position])
		var touch := InputEventScreenTouch.new()
		touch.position = Vector2(500, 500)
		touch.pressed = true
		entry._unhandled_input(touch)
		check(attempt.forwarded.all(func(at: Vector2) -> bool: return at == Vector2.ZERO),
				"%s: input meets an unmoved picture" % way)
		entry._attempt = null
		entry._playing = false
		entry._way.finish()
		image.free()
		attempt.profile.shutdown()
		attempt.profile.free()
		if not attempt.is_queued_for_deletion():
			attempt.view.free()
			attempt.free()
		else:
			attempt.view.free()
		await process_frame

	var attempt := attempt_for(short_definitions())
	var image := picture(entry, attempt, Vector2i(1920, 540))
	entry._attempt = attempt
	entry._playing = true
	await process_frame
	entry._toggle_panel()
	await process_frame
	await process_frame
	var band: float = panel.get_node("%Card").position.y * panel.get_node("SafeArea").scale.y
	var shown := drawn(image)
	check(shown.y < band and absf(shown.x - (band - shown.y) / 2) <= 1,
			"a short picture is centred above the sheet: %s in %s" % [shown, band])
	await resize(SIZES[0])
	await process_frame
	check(image.position == Vector2.ZERO and panel.visible, "no move beside the rail: %s" % image.position)
	check(image.size == Vector2(SIZES[0]), "the picture fits a turned screen: %s" % image.size)
	await resize(SIZES[2])
	await process_frame
	check(image.position.y < 0, "and it moves again on a tall window: %s" % image.position)
	check(image.size == Vector2(SIZES[2]), "and fits it: %s" % image.size)
	# The panel can close after the screen has turned and before the picture follows.
	root.size = SIZES[0]
	entry._toggle_panel()
	await process_frame
	await process_frame
	check(image.get_rect() == Rect2(Vector2.ZERO, SIZES[0]), "closing leaves it whole: %s" % image.get_rect())
	await opposite_landscape(entry)
	entry._attempt = null
	image.free()
	attempt.profile.shutdown()
	attempt.profile.free()
	attempt.view.free()
	attempt.free()
	panel = own
	entry.queue_free()
	await process_frame


func pad(button: JoyButton, pressed: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = pressed
	root.push_input(event)


func tap(button: JoyButton) -> void:
	pad(button, true)
	pad(button, false)


func tilt(axis: JoyAxis, value: float, device := 0) -> void:
	var event := InputEventJoypadMotion.new()
	event.device = device
	event.axis = axis
	event.axis_value = value
	root.push_input(event)


## One direction, from the arrow keys or the gamepad's pad. The pad goes through
## Input, which the engine's slider asks whether a direction was just pressed.
func go(with_pad: bool, step: Vector2i) -> void:
	if not with_pad:
		key({Vector2i.LEFT: KEY_LEFT, Vector2i.RIGHT: KEY_RIGHT, Vector2i.UP: KEY_UP,
				Vector2i.DOWN: KEY_DOWN}[step])
		return
	for pressed: bool in [true, false]:
		var event := InputEventJoypadButton.new()
		event.button_index = {Vector2i.LEFT: JOY_BUTTON_DPAD_LEFT, Vector2i.RIGHT: JOY_BUTTON_DPAD_RIGHT,
				Vector2i.UP: JOY_BUTTON_DPAD_UP, Vector2i.DOWN: JOY_BUTTON_DPAD_DOWN}[step]
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()


func accept(with_pad: bool) -> void:
	if with_pad:
		tap(JOY_BUTTON_A)
	else:
		key(KEY_ENTER)


func row_name() -> String:
	var control: Node = focus()
	while control != null and not control is Fields.Row:
		control = control.get_parent()
	return "" if control == null else (control as Fields.Row).title.text


func tab(page: String) -> Button:
	for button: Button in panel.get_node("%Nav").get_children():
		if button.get_meta("page") == page:
			return button
	return null


func offered(attempt: OfflineAttempt, seats := ["02"]) -> void:
	attempt.profile.choices = {"revision": 1, "actions": ["go"], "seats": seats}
	panel.refresh()


func rows_by_keys_and_pad() -> void:
	for window: Vector2i in SIZES:
		await resize(window)
		for with_pad: bool in [false, true]:
			var at := "%s %s" % [window, "pad" if with_pad else "keys"]
			var attempt := attempt_for(speed_definitions_with_presets())
			var fields := await open(attempt)
			offered(attempt)
			var dialog: CanvasLayer = panel.confirmation
			check(row_name() == "Preset", "%s starts on the first row: %s" % [at, row_name()])
			var walked := []
			for i: int in 4:
				go(with_pad, Vector2i.DOWN)
				walked.append(row_name())
				check(fields.selected.title.text == row_name(), "%s the focused row is selected" % at)
			check(walked == ["Speed", "Pacing", "Stats", "Effects"], "%s down walks the rows: %s" % [at, walked])
			go(with_pad, Vector2i.DOWN)
			check(focus() == panel.get_node("%Resume"), "%s below the last row is Resume: %s" % [at, focus()])
			go(with_pad, Vector2i.UP)
			if window.y < window.x:
				check(focus() == tab(Fields.SETTINGS), "%s above Resume on the rail are the pages: %s" % [at, focus()])
				go(with_pad, Vector2i.RIGHT)
			check(row_name() != "", "%s back in the list: %s" % [at, focus()])
			for i: int in 6:
				if row_name() != "Stats":
					go(with_pad, Vector2i.UP if row_name() == "Effects" else Vector2i.DOWN)
			check(row_name() == "Stats", "%s on the switch: %s" % [at, row_name()])

			go(with_pad, Vector2i.RIGHT)
			check(attempt.profile.state.saved.stats and row_name() == "Stats", "%s right turns a switch on" % at)
			go(with_pad, Vector2i.RIGHT)
			check(attempt.profile.state.saved.stats, "%s and it stays on" % at)
			go(with_pad, Vector2i.LEFT)
			check(not attempt.profile.state.saved.stats, "%s left turns it off" % at)
			accept(with_pad)
			check(attempt.profile.state.saved.stats, "%s activating a switch turns it once" % at)

			go(with_pad, Vector2i.UP)
			go(with_pad, Vector2i.RIGHT)
			var segments: Array = fields.selected.control.find_children("*", "Button", false, false)
			check(attempt.profile.state.saved.pacing == "balanced" and focus() == segments[1],
					"%s right takes the next segment and its focus: %s" % [at, focus()])
			go(with_pad, Vector2i.RIGHT)
			check(attempt.profile.state.saved.pacing == "balanced" and focus() == segments[1],
					"%s segments stop at the end" % at)
			go(with_pad, Vector2i.LEFT)
			check(attempt.profile.state.saved.pacing == "fidelity" and focus() == segments[0],
					"%s left takes the one before" % at)
			segments[1].grab_focus()
			accept(with_pad)
			check(attempt.profile.state.saved.pacing == "balanced", "%s activating a segment chooses it" % at)

			go(with_pad, Vector2i.DOWN)
			go(with_pad, Vector2i.DOWN)
			for i: int in 5:
				go(with_pad, Vector2i.RIGHT)
			check(row_name() == "Effects" and attempt.profile.state.saved.effects == "ultra",
					"%s right steps to the last choice: %s" % [at, attempt.profile.state.saved.effects])
			go(with_pad, Vector2i.LEFT)
			check(attempt.profile.state.saved.effects == "high", "%s left steps back" % at)

			for i: int in 3:
				go(with_pad, Vector2i.UP)
			var slider := focus() as HSlider
			check(row_name() == "Speed" and slider != null, "%s on the slider" % at)
			go(with_pad, Vector2i.RIGHT)
			go(with_pad, Vector2i.RIGHT)
			check(slider != null and slider.value == 3 and not dialog.visible and focus() == slider,
					"%s left and right move the slider: %s" % [at, slider.value if slider else -1.0])
			accept(with_pad)
			check(dialog.visible and dialog.details == PackedStringArray(["Speed: 2 → 4"]),
					"%s and activating applies it: %s" % [at, dialog.details])
			accept(with_pad)
			check(not dialog.visible and attempt.profile.state.saved.speed == 2 and focus() == slider,
					"%s Cancel has the focus first: %s" % [at, focus()])

			go(with_pad, Vector2i.UP)
			go(with_pad, Vector2i.RIGHT)
			check(dialog.visible, "%s right on a preset of the host asks" % at)
			var asked := focus()
			go(with_pad, Vector2i.RIGHT)
			check(focus() == dialog.get_ok_button(), "%s right reaches Change: %s" % [at, focus()])
			accept(with_pad)
			check(not dialog.visible and attempt.profile.state.saved.speed == 6
					and row_name() == "Preset" and focus() != asked, "%s Change applies the preset" % at)
			go(with_pad, Vector2i.UP)
			check(focus() == tab(Fields.SETTINGS), "%s above the first row is its page: %s" % [at, focus()])

			# The shoulder buttons go round the pages.
			tap(JOY_BUTTON_RIGHT_SHOULDER)
			check(fields.page == Fields.SESSION and focus() == fields.get_node("Actions/Action0"),
					"%s the right shoulder wraps to Session: %s" % [at, focus()])
			tap(JOY_BUTTON_RIGHT_SHOULDER)
			check(fields.page == Fields.SETTINGS and row_name() == "Preset", "%s and on to the settings" % at)
			tap(JOY_BUTTON_LEFT_SHOULDER)
			check(fields.page == Fields.SESSION and tab(Fields.SESSION).button_pressed, "%s the left shoulder goes back" % at)
			tap(JOY_BUTTON_LEFT_SHOULDER)
			check(fields.page == Fields.SETTINGS, "%s and wraps" % at)
			# A tab is a button like any other.
			tab(Fields.SESSION).grab_focus()
			accept(with_pad)
			check(fields.page == Fields.SESSION, "%s activating a tab shows its page" % at)
			done(attempt)


func speed_definitions_with_presets() -> Dictionary:
	var data := short_definitions()
	data.settings[0].merge({"max": 20}, true)
	return data


## Session, Resume and Leave with no settings and with every setting disabled.
func out_of_reach() -> void:
	var none := short_definitions()
	none.settings = []
	none.presets = []
	var disabled := short_definitions()
	disabled.settings = [setting("speed", "range", "performance", "host")]
	var emitted := []
	var resumed := func() -> void: emitted.append("resume")
	var left := func() -> void: emitted.append("leave")
	panel.resume.connect(resumed)
	panel.leave.connect(left)
	for window: Vector2i in SIZES:
		await resize(window)
		var portrait := window.y > window.x
		for with_pad: bool in [false, true]:
			for data: Dictionary in [none, disabled]:
				var at := "%s %s %s" % [window, "pad" if with_pad else "keys",
						"no settings" if data == none else "all disabled"]
				var attempt := attempt_for(data, data == none)
				var fields := await open(attempt)
				var resume: Button = panel.get_node("%Resume")
				var leave: Button = panel.get_node("%Leave")
				check(focus() == resume, "%s opens on Resume: %s" % [at, focus()])
				emitted.clear()
				accept(with_pad)
				check(emitted == ["resume"], "%s Resume works: %s" % [at, emitted])
				if data == disabled:
					# To the pages, then to Session.
					go(with_pad, Vector2i.UP)
					check(focus() == tab(Fields.SETTINGS), "%s up from Resume: %s" % [at, focus()])
					go(with_pad, Vector2i.LEFT if portrait else Vector2i.UP)
					check(focus() == tab(Fields.SESSION), "%s the Session tab: %s" % [at, focus()])
					accept(with_pad)
					check(fields.page == Fields.SESSION, "%s Session opens" % at)
					go(with_pad, Vector2i.DOWN if portrait else Vector2i.RIGHT)
				else:
					go(with_pad, Vector2i.UP if portrait else Vector2i.RIGHT)
				check(focus() == leave, "%s Leave is reached: %s" % [at, focus()])
				go(with_pad, Vector2i.DOWN)
				check(focus() == resume, "%s Resume below Leave: %s" % [at, focus()])
				leave.grab_focus()
				go(with_pad, Vector2i.UP)
				check(focus() == tab(Fields.SESSION), "%s the page above Leave: %s" % [at, focus()])
				if portrait:
					go(with_pad, Vector2i.UP)
					check(focus() == panel.get_node("%Close"), "%s Close above the tabs" % at)
					emitted.clear()
					accept(with_pad)
					check(emitted == ["resume"], "%s Close works" % at)
					go(with_pad, Vector2i.DOWN)
					check(focus() == tab(Fields.SESSION), "%s and back to the tabs" % at)
					go(with_pad, Vector2i.DOWN)
				else:
					go(with_pad, Vector2i.RIGHT)
				emitted.clear()
				accept(with_pad)
				check(panel.confirmation.visible and focus() == panel.confirmation.get_cancel_button(),
						"%s Leave asks: %s" % [at, focus()])
				go(with_pad, Vector2i.RIGHT)
				accept(with_pad)
				check(emitted == ["leave"], "%s and leaves: %s" % [at, emitted])
				done(attempt)
	panel.resume.disconnect(resumed)
	panel.leave.disconnect(left)


func session_by_pad() -> void:
	for window: Vector2i in SIZES:
		await resize(window)
		var data := short_definitions()
		data.seats = []
		var ids := []
		for index: int in 31:
			ids.append("%02d" % index)
			data.seats.append({"id": ids[-1], "label": "Seat %d" % index})
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		offered(attempt, ids)
		tap(JOY_BUTTON_LEFT_SHOULDER)
		for i: int in 3:
			await process_frame
		var grid: GridContainer = fields.get_node("Seats")
		var seats := grid.get_children()
		check(focus() == fields.get_node("Actions/Action0"), "%s the first game button: %s" % [window, focus()])
		go(true, Vector2i.DOWN)
		check(focus() == seats[0], "%s down to the seats: %s" % [window, focus()])
		go(true, Vector2i.RIGHT)
		check(focus() == seats[1], "%s right along a line: %s" % [window, focus()])
		go(true, Vector2i.DOWN)
		check(focus() == seats[1 + grid.columns], "%s down a line: %s" % [window, focus()])
		go(true, Vector2i.LEFT)
		check(focus() == seats[grid.columns], "%s left along it: %s" % [window, focus()])
		var lines := 0
		while focus() != panel.get_node("%Leave") and lines < 40:
			go(true, Vector2i.DOWN)
			lines += 1
			await process_frame
			var view: Rect2 = panel.get_node("%ProfileScroll").get_global_rect()
			check(view.grow(panel.get_node("SafeArea").scale.y + 1).encloses(focus().get_global_rect()),
					"%s the focus stays in view: %s in %s" % [window, focus().get_global_rect(), view])
		# From the second line to the last, then on to Leave.
		check(focus() == panel.get_node("%Leave") and lines == ceili(31.0 / grid.columns) - 1,
				"%s line by line to Leave: %d lines of %d" % [window, lines, grid.columns])
		go(true, Vector2i.UP)
		check(focus() in seats, "%s back up into the seats: %s" % [window, focus()])
		done(attempt)


func stick() -> void:
	await resize(SIZES[0])
	var attempt := attempt_for(short_definitions())
	await open(attempt)
	tilt(JOY_AXIS_LEFT_Y, 0.3)
	check(row_name() == "Preset", "a small tilt does nothing")
	for value: float in [0.6, 0.8, 1.0, 0.4, 0.9]:
		tilt(JOY_AXIS_LEFT_Y, value)
	check(row_name() == "Speed", "one tilt moves one row: %s" % row_name())
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	tilt(JOY_AXIS_LEFT_Y, 1.0)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	tilt(JOY_AXIS_LEFT_Y, -1.0)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	check(row_name() == "Speed", "down and up again: %s" % row_name())
	tilt(JOY_AXIS_LEFT_Y, 1.0)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	tilt(JOY_AXIS_LEFT_X, 1.0)
	var segments: Array = (panel.get_node("%ProfileFields") as Fields).selected.control.find_children(
			"*", "Button", false, false)
	check(row_name() == "Pacing" and attempt.profile.state.saved.pacing == "balanced" and focus() == segments[1],
			"a sideways tilt changes the value: %s" % attempt.profile.state.saved.pacing)
	tilt(JOY_AXIS_LEFT_X, 0.0)
	done(attempt)


func dialog_by_keys_and_pad() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	var values := {}
	for index: int in 20:
		data.settings.append(setting("shared_%d" % index, "bool", "sound", "host"))
		values["shared_%d" % index] = true
	data.presets = [{"id": "all", "label": "All", "values": values}]
	var attempt := attempt_for(data)
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	preset(fields, "all")
	await process_frame
	await process_frame
	var scroll: ScrollContainer = dialog.get_node("%ChangeScroll")
	check(dialog.visible and scroll.get_v_scroll_bar().visible and scroll.scroll_vertical == 0,
			"a long list of changes scrolls")
	go(true, Vector2i.DOWN)
	go(false, Vector2i.DOWN)
	check(scroll.scroll_vertical == 88, "down reads on: %d" % scroll.scroll_vertical)
	go(true, Vector2i.UP)
	check(scroll.scroll_vertical == 44, "up goes back: %d" % scroll.scroll_vertical)
	var buttons := [dialog.get_cancel_button(), dialog.get_ok_button()]
	for code: Key in [KEY_TAB, KEY_TAB, KEY_TAB, KEY_LEFT, KEY_LEFT, KEY_RIGHT, KEY_RIGHT]:
		key(code)
		check(focus() in buttons, "the focus stays in the dialog: %s" % focus())
	for button: JoyButton in [JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_RIGHT_SHOULDER]:
		var page: String = fields.page
		tap(button)
		check(fields.page == page and dialog.visible, "the pages wait for the dialog")
	for close: Callable in [func() -> void: tap(JOY_BUTTON_B), func() -> void: key(KEY_ESCAPE)]:
		if not dialog.visible:
			preset(fields, "all")
		close.call()
		check(not dialog.visible and panel.visible and not attempt.profile.state.saved.shared_0,
				"B and Escape close the dialog only")
	preset(fields, "all")
	buttons[1].grab_focus()
	tap(JOY_BUTTON_A)
	check(not dialog.visible and attempt.profile.state.saved.shared_19 and attempt.events.size() == 1,
			"A on Change applies")
	done(attempt)


## A held key repeats for as long as the panel or its dialog takes input.
## The host can change a value while the question about it is open. The question
## then shows the current values, so Change never sends one it did not list.
func stale_question() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	data.settings.append(setting("shared", "bool", "sound", "host"))
	data.presets = [{"id": "fast", "label": "Fast", "values": {"speed": 6, "shared": false, "stats": true}}]
	var attempt := attempt_for(data)
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	var ok: Button = dialog.get_ok_button()
	preset(fields, "fast")
	check(dialog.details == PackedStringArray(["Speed: 2 → 6"]), "only speed differs: %s" % [dialog.details])
	ok.grab_focus()
	attempt.profile.acknowledge({"speed": 2})
	panel.refresh()
	check(dialog.visible and focus() == ok, "an update that changes nothing shown leaves the question alone")
	await process_frame
	await process_frame
	var at := ok.get_global_transform_with_canvas() * (ok.size / 2)
	mouse(at, true)
	attempt.profile.acknowledge({"shared": true})
	panel.refresh()
	mouse(at, false)
	check(dialog.visible and attempt.events.is_empty() and attempt.profile.state.saved.shared
			and attempt.profile.state.saved.speed == 2, "a press begun on the old question confirms nothing")
	check(dialog.details == PackedStringArray(["Speed: 2 → 6", "Shared: On → Off"])
			and dialog.get_node("%Changes").text == "\n".join(dialog.details)
			and focus() == dialog.get_cancel_button(),
			"the question is asked again with Cancel focused: %s, %s" % [dialog.details, focus()])
	attempt.profile.acknowledge({"speed": 4})
	panel.refresh()
	check(dialog.details == PackedStringArray(["Speed: 4 → 6", "Shared: On → Off"]),
			"the old values are the current ones: %s" % [dialog.details])
	ok.pressed.emit()
	check(sent_values(attempt) == [{"speed": 6, "shared": false}] and attempt.profile.state.saved.stats,
			"Change sends what is listed: %s" % [sent_values(attempt)])

	edit(fields, "speed", 2)
	ok.pressed.emit()
	attempt.profile.acknowledge({"shared": false})
	edit(fields, "stats", false)
	attempt.events.clear()
	preset(fields, "fast")
	check(dialog.visible, "asks about speed once more")
	attempt.profile.acknowledge({"speed": 6})
	panel.refresh()
	check(not dialog.visible and attempt.profile.state.saved.stats and attempt.events.is_empty(),
			"nothing left to ask applies the rest: %s" % [sent_values(attempt)])
	done(attempt)


## The stick scrolls a long question and moves between its buttons.
func dialog_stick() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	var values := {}
	for index: int in 20:
		data.settings.append(setting("shared_%d" % index, "bool", "sound", "host"))
		values["shared_%d" % index] = true
	data.presets = [{"id": "all", "label": "All", "values": values}]
	var attempt := attempt_for(data)
	var fields := await open(attempt)
	var dialog: CanvasLayer = panel.confirmation
	preset(fields, "all")
	await process_frame
	await process_frame
	var scroll: ScrollContainer = dialog.get_node("%ChangeScroll")
	for value: float in [0.8, 1.0, 0.9]:
		tilt(JOY_AXIS_LEFT_Y, value)
	check(scroll.scroll_vertical == 44, "one tilt scrolls one row: %d" % scroll.scroll_vertical)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	tilt(JOY_AXIS_LEFT_Y, -1.0)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	check(scroll.scroll_vertical == 0, "and back: %d" % scroll.scroll_vertical)
	tilt(JOY_AXIS_LEFT_X, 1.0)
	check(focus() == dialog.get_ok_button(), "right goes to Change: %s" % focus())
	tilt(JOY_AXIS_LEFT_X, 0.0)
	tilt(JOY_AXIS_LEFT_X, -1.0)
	check(focus() == dialog.get_cancel_button(), "left goes to Cancel: %s" % focus())
	tilt(JOY_AXIS_LEFT_X, 0.0)
	dialog.dismiss()
	done(attempt)


func help_line() -> String:
	return (panel.get_node("%HelpText") as RichTextLabel).get_parsed_text()


## The preset row's mark and help speak for one preset, not for all of them.
func preset_scope() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	data.settings = [setting("speed", "range", "performance", "host", {"applies": "session"}),
			setting("stats", "bool", "display")]
	data.presets = [{"id": "mine", "label": "Mine", "values": {"stats": true}},
			{"id": "theirs", "label": "Theirs", "values": {"speed": 6}}]
	var mine_help := "This device. Takes effect now."
	var theirs_help := "All seats. Takes effect next session."
	for count: int in [2, 4]:
		if count == 4:
			data.presets.append({"id": "other", "label": "Other", "values": {"speed": 4}})
			data.presets.append({"id": "last", "label": "Last", "values": {"speed": 5}})
		var at := "%d presets" % count
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		var row: Fields.Row = fields.page_rows()[0]
		var rows_below: float = fields.page_rows()[1].position.y
		# The focus opens on the first segment, or on an arrow, which is no preset.
		check(fields.selected == row and not row.mark.visible and help_line() == (mine_help if count == 2 else ""),
				"%s opening: %s, '%s'" % [at, row.mark.visible, help_line()])
		if count == 2:
			panel.get_node("%Resume").grab_focus()
			check(fields.selected == row and not row.mark.visible and help_line() == ""
					and not panel.get_node("%HelpIcon").visible,
					"%s Custom says nothing: %s, '%s'" % [at, row.mark.visible, help_line()])
			var buttons: Array = row.control.find_children("*", "Button", false, false)
			(buttons[1] as Button).grab_focus()
			check(row.mark.visible and help_line() == theirs_help, "%s the focused preset: '%s'" % [
					at, help_line()])
			await process_frame
			check(fields.page_rows()[1].position.y == rows_below, "%s the mark moves nothing" % at)
			(buttons[0] as Button).grab_focus()
			check(not row.mark.visible and help_line() == mine_help, "%s and the next one: '%s'" % [
					at, help_line()])
			(buttons[0] as Button).pressed.emit()
			panel.get_node("%Resume").grab_focus()
			check(fields.selected == row and not row.mark.visible and help_line() == mine_help,
					"%s else the current one: '%s'" % [at, help_line()])
			(buttons[1] as Button).grab_focus()
			set_access(attempt, false)
			(buttons[0] as Button).grab_focus()
			check(not row.mark.visible and help_line() == mine_help, "%s without control: '%s'" % [
					at, help_line()])
		else:
			var next: Button = row.control.get_node("Next")
			next.grab_focus()
			next.pressed.emit()
			check(not row.mark.visible and help_line() == mine_help, "%s the shown preset: '%s'" % [
					at, help_line()])
			next.pressed.emit()
			panel.confirmation.get_ok_button().pressed.emit()
			check(row.mark.visible and help_line() == theirs_help, "%s follows the stepper: '%s'" % [
					at, help_line()])
			set_access(attempt, false)
			(row.control.get_node("Previous") as Button).pressed.emit()
			check(fields.selected == row and not row.mark.visible and help_line() == mine_help,
					"%s without control: '%s'" % [at, help_line()])
		done(attempt)


## A size change that merges or splits the categories keeps the focus on a page
## button, and it still works.
func tabs_keep_focus() -> void:
	for with_pad: bool in [false, true]:
		for windows: Array in [[SIZES[0], SIZES[2]], [SIZES[2], SIZES[0]]]:
			for focused: String in ["session", "page"]:
				await resize(windows[0])
				# Too many rows for one page in landscape only.
				var data := long_definitions()
				data.settings = data.settings.slice(0, 10)
				var attempt := attempt_for(data)
				var fields := await open(attempt)
				var from: String = Fields.SESSION if focused == "session" else fields.page
				var pages := Array(fields.pages())
				tab(from).grab_focus()
				await resize(windows[1])
				var at := "%s to %s from %s, pad %s" % [windows[0], windows[1], from, with_pad]
				check(Array(fields.pages()) != pages, "%s the pages changed: %s" % [at, fields.pages()])
				var expected := tab(Fields.SESSION if focused == "session" else fields.page)
				check(focus() == expected, "%s keeps a page button focused: %s" % [at, focus()])
				accept(with_pad)
				check(fields.page == expected.get_meta("page") and focus() == expected, "%s it works: %s" % [
						at, fields.page])
				done(attempt)


## The list the pages are chosen for is what the opening help leaves of it.
func long_help_pages() -> void:
	await resize(SIZES[0])
	var data := short_definitions()
	data.presets = []
	data.settings = []
	for index: int in 5:
		data.settings.append(setting("item_%d" % index, "bool", "performance" if index < 3 else "display"))
	# Wide letters make the longest help more lines than the strip shows.
	var long := "WWWW ".repeat(40).strip_edges()
	for case: Array in [["short help", -1], ["long help on the first row", 0], ["long help further down", 2]]:
		for item: Dictionary in data.settings:
			item.erase("help")
		if case[1] >= 0:
			data.settings[case[1]].help = long
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		var one := Array(fields.pages()) == [Fields.SESSION, Fields.SETTINGS]
		check(one == (case[1] != 0), "%s: %s" % [case[0], fields.pages()])
		var pages := Array(fields.pages())
		for row: Fields.Row in fields.page_rows():
			row.focus_target().grab_focus()
			await process_frame
			await process_frame
			check(Array(fields.pages()) == pages, "%s: moving through rows keeps the pages" % case[0])
		if case[1] == 2:
			# The selected row is the one that counts on a size change.
			fields.page_rows()[2].focus_target().grab_focus()
			await resize(SIZES[0] + Vector2i(2, 0))
			check(Array(fields.pages()) == [Fields.SESSION, "performance", "display"] and fields.page == "performance",
					"long help selected, then a new size: %s" % [fields.pages()])
		done(attempt)


func one_group_pages() -> void:
	await resize(SIZES[0])
	for count: int in [2, 12]:
		var data := short_definitions()
		data.presets = []
		data.settings = []
		for index: int in count:
			data.settings.append(setting("item_%d" % index, "bool", "display"))
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		var page := Fields.SETTINGS if count == 2 else "display"
		check(Array(fields.pages()) == [Fields.SESSION, page] and fields.page == page,
				"%d rows of one group: %s" % [count, fields.pages()])
		var headings := fields.get_children().filter(func(node: Node) -> bool: return node is Label and node.visible)
		check(headings.size() == (1 if count == 2 else 0), "%d rows: %d headings" % [count, headings.size()])
		done(attempt)


func held_keys() -> void:
	await resize(SIZES[0])
	var attempt := attempt_for(speed_definitions_with_presets())
	var fields := await open(attempt)
	push_key(KEY_DOWN, true)
	var first := row_name()
	held(KEY_DOWN)
	held(KEY_DOWN)
	push_key(KEY_DOWN, false)
	check(first == "Speed" and row_name() == "Stats", "a held arrow walks the rows: %s, %s" % [first, row_name()])

	while row_name() != "Speed":
		key(KEY_UP)
	var slider := focus() as HSlider
	check(slider != null, "on the slider")
	push_key(KEY_RIGHT, true)
	held(KEY_RIGHT)
	held(KEY_RIGHT)
	push_key(KEY_RIGHT, false)
	check(slider != null and slider.value == 4, "a held arrow keeps stepping a slider's ticks: %s" % [
			slider.value if slider else -1.0])

	done(attempt)

	attempt = attempt_for(shared_definitions())
	fields = await open(attempt)
	preset(fields, "all")
	await process_frame
	await process_frame
	var scroll: ScrollContainer = panel.confirmation.get_node("%ChangeScroll")
	push_key(KEY_DOWN, true)
	held(KEY_DOWN)
	held(KEY_DOWN)
	push_key(KEY_DOWN, false)
	check(scroll.scroll_vertical == 132, "a held arrow reads on in the dialog: %d" % scroll.scroll_vertical)
	push_key(KEY_ESCAPE, true)
	held(KEY_ESCAPE)
	held(KEY_ESCAPE)
	push_key(KEY_ESCAPE, false)
	check(not panel.confirmation.visible and panel.visible, "a held Escape closes the dialog and no more")
	done(attempt)


## A gamepad sends one press for a held button, and the panel repeats it.
func held_pad() -> void:
	await resize(SIZES[0])
	var attempt := attempt_for(short_definitions())
	var fields := await open(attempt)
	tap(JOY_BUTTON_DPAD_DOWN)
	await wait(0.8)
	check(row_name() == "Speed", "a released direction moves once: %s" % row_name())
	pad(JOY_BUTTON_DPAD_DOWN, true)
	check(row_name() == "Pacing", "a press moves at once: %s" % row_name())
	await wait(0.8)
	var later := row_name()
	pad(JOY_BUTTON_DPAD_DOWN, false)
	await wait(0.2)
	check(later != "Pacing" and row_name() == later, "a held one repeats until released: %s, %s" % [
			later, row_name()])

	done(attempt)

	attempt = attempt_for(shared_definitions())
	fields = await open(attempt)
	preset(fields, "all")
	await process_frame
	await process_frame
	var scroll: ScrollContainer = panel.confirmation.get_node("%ChangeScroll")
	pad(JOY_BUTTON_DPAD_DOWN, true)
	await wait(0.8)
	var read := scroll.scroll_vertical
	pad(JOY_BUTTON_DPAD_DOWN, false)
	await wait(0.2)
	check(read > 44 and scroll.scroll_vertical == read, "and reads on in the dialog: %d, %d" % [
			read, scroll.scroll_vertical])
	done(attempt)


## The pad's Right or a tilt of the stick, through Input, which the engine's
## slider asks whether a direction is held.
func hold_right(with_stick: bool, down: bool) -> void:
	var event: InputEvent
	if with_stick:
		var motion_event := InputEventJoypadMotion.new()
		motion_event.axis = JOY_AXIS_LEFT_X
		motion_event.axis_value = 1.0 if down else 0.0
		event = motion_event
	else:
		var button := InputEventJoypadButton.new()
		button.button_index = JOY_BUTTON_DPAD_RIGHT
		button.pressed = down
		event = button
	Input.parse_input_event(event)
	Input.flush_buffered_events()


## A direction held on a slider ends with the slider's focus.
func held_leaving() -> void:
	await resize(SIZES[0])
	var data := speed_definitions()
	data.settings[0].merge({"scope": "device", "max": 100}, true)
	for with_stick: bool in [false, true]:
		for away: String in ["Resume", "Pacing"]:
			var at := "%s held, focus to %s" % ["stick" if with_stick else "pad", away]
			var attempt := attempt_for(data)
			var fields := await open(attempt)
			var edits := []
			var record := func(_method: String, args: Dictionary) -> void: edits.append(args.patch.get("speed"))
			fields.edit.connect(record)
			var slider: HSlider = fields.page_rows()[0].focus_target()
			var other: Control = panel.get_node("%Resume") if away == "Resume" \
					else fields.page_rows()[1].focus_target()
			slider.grab_focus()
			var start := slider.value
			hold_right(with_stick, true)
			check(slider.value == start + 1, "%s: a press steps once: %s" % [at, slider.value])
			await wait(0.8)
			check(slider.value > start + 1, "%s: a held one repeats: %s" % [at, slider.value])
			other.grab_focus()
			await process_frame
			var left := slider.value
			check(edits == [left + 1], "%s: leaving applies the number: %s" % [at, edits])
			await wait(0.8)
			hold_right(with_stick, false)
			await wait(0.7)
			check(slider.value == left and edits == [left + 1], "%s: nothing steps after: %s %s" % [
					at, slider.value, edits])
			check(attempt.profile.state.saved.pacing == data.settings[1].default,
					"%s: nor does the row it went to" % at)
			slider.grab_focus()
			hold_right(with_stick, true)
			await wait(0.2)
			hold_right(with_stick, false)
			await wait(0.7)
			check(slider.value == left + 1, "%s: the next press steps once: %s of %s" % [at, slider.value, left])
			fields.edit.disconnect(record)
			done(attempt)


## Range numbers have only the decimals that tell the ticks apart, and the
## slider stays in the list whatever their width.
func tick_numbers() -> void:
	var cases := [
		[{"min": 0, "max": 1, "step": 0.1}, {3: "0.3", 7: "0.7", 10: "1.0"}],
		[{"min": 1, "max": 8, "step": 1}, {0: "1", 7: "8"}],
		[{"min": 0, "max": 1, "step": 0.25}, {0: "0.00", 1: "0.25", 3: "0.75", 4: "1.00"}],
		[{"min": 0.5, "max": 3.5, "step": 1}, {0: "0.5", 2: "2.5"}],
		[{"min": -0.3, "max": 0.3, "step": 0.1}, {0: "-0.3", 3: "0.0"}],
		[{"min": 0, "max": 300, "step": 100}, {2: "200"}],
		[{"min": 1000000000.0, "max": 1000000000.1, "step": 0.01}, {3: "1000000000.03"}],
	]
	for case: Array in cases:
		var item := setting("n", "range", "display", "device", case[0])
		for tick: int in case[1]:
			var text := Fields.value_text(item, Schema.range_value(item, tick))
			check(text == case[1][tick], "tick %d of %s reads %s" % [tick, case[0], text])
		var texts := {}
		for tick: int in int(Schema.range_last_tick(item)) + 1:
			texts[Fields.value_text(item, Schema.range_value(item, tick))] = true
		check(texts.size() == int(Schema.range_last_tick(item)) + 1, "every tick of %s differs" % [case[0]])

	for large: bool in [false, true]:
		for case: Array in [cases[0], cases[6]]:
			await resize(SIZES[0])
			var data := speed_definitions()
			data.settings[0] = setting("speed", "range", "performance", "device", case[0])
			data.settings[0].default = case[0].min
			if large:
				enlarge(SIZES[0], doubled())
			var attempt := attempt_for(data)
			var fields := await open(attempt)
			var row: Fields.Row = fields.page_rows()[0]
			var slider: HSlider = row.focus_target()
			var number: Label = slider.get_parent().get_child(0)
			var scroll: ScrollContainer = panel.get_node("%ProfileScroll")
			var at := "%s text, %s" % ["doubled" if large else "normal", case[0]]
			var places := []
			for tick: int in int(slider.max_value) + 1:
				slider.value = tick
				for i: int in 3:
					await process_frame
				var view := scroll.get_global_rect().grow(1)
				var box := slider.get_global_rect()
				var shown := number.get_global_rect()
				check(box.position.x >= view.position.x and box.end.x <= view.end.x
						and shown.position.x >= view.position.x and shown.end.x <= view.end.x,
						"%s tick %d: slider and number in the list: %s %s in %s" % [at, tick, box, shown, view])
				check(number.get_line_count() == number.get_visible_line_count()
						and (number.autowrap_mode != TextServer.AUTOWRAP_OFF or number.size.x + 0.5
						>= number.get_theme_font("font").get_string_size(number.text, HORIZONTAL_ALIGNMENT_LEFT,
						-1, number.get_theme_font_size("font_size")).x), "%s tick %d: number whole" % [at, tick])
				check(not shown.grow(-1).intersects(box.grow(-1)), "%s tick %d: apart" % [at, tick])
				var place := [slider.global_position.x, slider.size.x, row.size.y]
				if place not in places:
					places.append(place)
			check(places.size() == 1, "%s: the slider stays put: %s" % [at, places])
			done(attempt)
			restore()


## A preset that changes enough settings for the dialog to scroll.
func shared_definitions() -> Dictionary:
	var data := short_definitions()
	var values := {}
	for index: int in 20:
		data.settings.append(setting("shared_%d" % index, "bool", "sound", "host"))
		values["shared_%d" % index] = true
	data.presets = [{"id": "all", "label": "All", "values": values}]
	return data


## Twelve settings in one group and 21 in all, of every control, and with a
## language its labels.
func limit_definitions(language := "") -> Dictionary:
	var data := short_definitions()
	data.settings = []
	var made := 0
	for group: Array in [["performance", 5], ["display", 12], ["sound", 4]]:
		for index: int in group[1]:
			var key := "%s_%d" % [group[0], index]
			var scope := "host" if index == 1 else "device"
			var item: Dictionary
			match index % 4:
				0:
					item = setting(key, "bool", group[0], scope)
				1:
					item = setting(key, "range", group[0], scope)
				2:
					item = setting(key, "enum", group[0], scope, options(["Low", "High"]))
				3:
					item = setting(key, "enum", group[0], scope, options(["Low", "Medium", "High", "Ultra"]))
			item.help = "How much detail is drawn. Lower values save power."
			if not language.is_empty():
				var words: Array = LANGUAGES[language]
				item.label = "%s %d" % [words[0][made % words[0].size()], made]
				item.help = " ".join(words[0])
				if item.type == "enum":
					var at := 0
					for option: Dictionary in item.options:
						option.label = words[1][at if item.options.size() > 2 else at + 2]
						at += 1
			data.settings.append(item)
			made += 1
	data.presets = [{"id": "fast", "label": "Fast", "values": {"performance_1": 6, "display_1": 3}},
			{"id": "smooth", "label": "Smooth", "values": {"performance_1": 3}}]
	if not language.is_empty():
		var words: Array = LANGUAGES[language]
		data.presets[0].label = words[1][0]
		data.presets[1].label = words[1][3]
		data.actions[0].label = words[0][1]
		data.seats[0].label = words[0][3]
	return data


func visible_controls(under: Node, types: Array) -> Array:
	var found := []
	for type: String in types:
		found.append_array(under.find_children("*", type, true, false).filter(
				func(control: Control) -> bool: return control.is_visible_in_tree()))
	return found


## The name a screen reader says for each control that can be used.
func check_names(under: Node, at: String) -> void:
	for control: Control in visible_controls(under, ["BaseButton", "Slider"]):
		check(not control.accessibility_name.is_empty(), "%s name of %s" % [at, control.get_path()])


func check_targets(under: Node, at: String) -> void:
	var least := Vector2.INF
	for control: Control in visible_controls(under, ["BaseButton", "Slider"]):
		least = least.min(control.size)
		check(control.size.x >= 44 and control.size.y >= 44, "%s target %s: %s" % [
				at, control.accessibility_name, control.size])
	print("%s smallest target %s" % [at, least])


func limits(window: Vector2i) -> void:
	var attempt := attempt_for(limit_definitions())
	var fields := await open(attempt)
	var at := "LIMITS %dx%d" % [window.x, window.y]
	panel.show_page("display")
	await process_frame
	await process_frame
	var scale_by: float = panel.get_node("SafeArea").scale.y
	var scroll: ScrollContainer = panel.get_node("%ProfileScroll")
	var view := scroll.get_global_rect().grow(1)
	var rows := fields.page_rows()
	var full := rows.filter(func(row: Control) -> bool: return view.encloses(row.get_global_rect())).size()
	var area: Vector2 = panel.get_node("SafeArea").size
	var tall := window.y > window.x
	print("%s area %.0fx%.0f card %s list %s rows %d of %d, row heights %s" % [at, area.x, area.y,
			panel.get_node("%Card").size, scroll.size, full, rows.size(),
			rows.map(func(row: Control) -> float: return row.size.y)])
	check(rows.size() == 12, "%s twelve settings in one group: %d" % [at, rows.size()])
	if tall:
		check(scroll.size.y >= 10 * 44 and full >= 10, "%s room for ten rows: %s, %d" % [at, scroll.size, full])
	else:
		check(full >= 6, "%s six full rows: %d" % [at, full])
	var screen := Rect2(Vector2.ZERO, window).grow(1)
	for label: Label in [panel.get_node("%Access"), panel.get_node("%Fps")]:
		check(label.is_visible_in_tree() and label.size.y > 1 and screen.encloses(label.get_global_rect()),
				"%s stats line on screen: %s" % [at, label.get_global_rect()])
	var tabs := panel.get_node("%Nav").get_children()
	var nav := (panel.get_node("%NavScroll") as Control).get_global_rect().grow(1)
	check(tabs.size() == 4, "%s Session and three categories: %d" % [at, tabs.size()])
	for button: Button in tabs:
		check(nav.encloses(button.get_global_rect()) and screen.encloses(button.get_global_rect()),
				"%s category on screen: %s" % [at, button.text])
	for page: String in fields.pages():
		panel.show_page(page)
		await process_frame
		await process_frame
		check_targets(panel, "%s %s" % [at, page])
		check_names(panel, at)
		for row: Fields.Row in fields.page_rows():
			check(row.size.y >= 44 and row.size.y * scale_by > 1, "%s row target %s" % [at, row.title.text])
	done(attempt)


## Text is whole: every label and button has the size its lines need.
func check_text(under: Node, at: String) -> void:
	for label: Label in visible_controls(under, ["Label"]):
		if label.text.is_empty():
			continue
		var needed := label.get_minimum_size()
		check(label.get_visible_line_count() == label.get_line_count() and label.size.x >= needed.x - 0.5
				and label.size.y >= needed.y - 0.5 and label.size.y > 1,
				"%s text of '%s': %d of %d lines, %s for %s" % [at, label.text,
				label.get_visible_line_count(), label.get_line_count(), label.size, needed])
	for button: Button in visible_controls(under, ["Button"]):
		var needed := button.get_minimum_size()
		check(button.size.x >= needed.x - 0.5 and button.size.y >= needed.y - 0.5,
				"%s text of button '%s': %s for %s" % [at, button.text, button.size, needed])
	for text: RichTextLabel in visible_controls(under, ["RichTextLabel"]):
		check(text.size.y >= text.get_content_height() - 0.5, "%s help is whole: %s for %d" % [
				at, text.size, text.get_content_height()])


func check_apart(controls: Array, at: String) -> void:
	var shown := controls.filter(func(control: Control) -> bool: return control.is_visible_in_tree())
	for first: int in shown.size():
		for second: int in range(first + 1, shown.size()):
			var one: Rect2 = shown[first].get_global_rect().grow(-0.5)
			check(not one.intersects(shown[second].get_global_rect()), "%s %s over %s: %s, %s" % [at,
					shown[first].name, shown[second].name, one, shown[second].get_global_rect()])


## Spanish or Chinese labels, doubled text and a cutout on the left or at the top.
func large_text(window: Vector2i, language: String) -> void:
	var at := "%dx%d %s large" % [window.x, window.y, language]
	var large := doubled()
	var safe := enlarge(window, large)
	var attempt := attempt_for(limit_definitions(language))
	var fields := await open(attempt)
	offered(attempt)
	var scroll: ScrollContainer = panel.get_node("%ProfileScroll")
	var within := safe.grow(1)
	for page: String in fields.pages():
		panel.show_page(page)
		for i: int in 3:
			await process_frame
		var here := "%s %s" % [at, page]
		check_text(panel, here)
		check_names(panel, here)
		check_targets(panel, here)
		check_apart([panel.get_node("%Header"), panel.get_node("%Banner"), panel.get_node("%NavScroll"),
				scroll, panel.get_node("%Help"), panel.get_node("%Resume")], here)
		check_apart(panel.get_node("%Header/Row").get_children(), here)
		check_apart(panel.get_node("%Nav").get_children(), here)
		var rows := fields.page_rows()
		check_apart(rows, here)
		for row: Fields.Row in rows:
			check(row.title.get_theme_font_size("font_size") == 2 * THEME.get_font_size("font_size", "Label")
					or row.title.get_theme_font_size("font_size") == 2 * THEME.default_font_size,
					"%s text is doubled: %d" % [here, row.title.get_theme_font_size("font_size")])
		var nav: ScrollContainer = panel.get_node("%NavScroll")
		for control: Control in [panel.get_node("%Header"), panel.get_node("%Resume"), scroll, nav]:
			check(within.encloses(control.get_global_rect()), "%s inside the safe area: %s %s" % [
					here, control.name, control.get_global_rect()])
		# Large tabs can need scrolling, and each is then whole.
		for button: Button in panel.get_node("%Nav").get_children():
			nav.ensure_control_visible(button)
			await process_frame
			check(nav.get_global_rect().grow(panel.get_node("SafeArea").scale.y + 1).encloses(
					button.get_global_rect()), "%s tab %s scrolls into view: %s in %s" % [
					here, button.text, button.get_global_rect(), nav.get_global_rect()])
		# The list scrolls in whole units, so allow one of them.
		var view := scroll.get_global_rect().grow(panel.get_node("SafeArea").scale.y + 1)
		await check_reachable(rows, scroll, here)
		for row: Fields.Row in rows:
			check_apart([row.title, row.control] + ([row.mark] if row.mark != null else []), here)
			scroll.ensure_control_visible(row)
			await process_frame
			check(view.encloses(row.get_global_rect()), "%s row %s scrolls into view: %s in %s" % [
					here, row.title.text, row.get_global_rect(), view])
		if page == Fields.SESSION:
			for button: Control in fields.session_targets() + [panel.get_node("%Leave")]:
				scroll.ensure_control_visible(button)
				await process_frame
				check(view.encloses(button.get_global_rect()), "%s %s scrolls into view" % [here, button.name])
	panel.show_page(fields.first_page())
	preset(fields, "fast")
	for i: int in 3:
		await process_frame
	var dialog: CanvasLayer = panel.confirmation
	check(dialog.visible, "%s the preset asks" % at)
	check_text(dialog, at + " dialog")
	check_names(dialog, at + " dialog")
	check_targets(dialog, at + " dialog")
	check(within.encloses(dialog.get_node("%Panel").get_global_rect()), "%s dialog inside the safe area: %s" % [
			at, dialog.get_node("%Panel").get_global_rect()])
	dialog.dismiss()
	done(attempt)
	restore()


func doubled() -> Theme:
	var large: Theme = THEME.duplicate(true)
	large.default_font_size *= 2
	for type: String in large.get_font_size_type_list():
		for item: String in large.get_font_size_list(type):
			large.set_font_size(item, type, large.get_font_size(item, type) * 2)
	return large


## Uses a theme, and a cutout on the left or at the top. Returns the safe area.
func enlarge(window: Vector2i, large: Theme) -> Rect2:
	var tall := window.y > window.x
	var safe := Rect2(Vector2(0, 110), Vector2(window) - Vector2(0, 170)) if tall \
			else Rect2(Vector2(110, 0), Vector2(window) - Vector2(150, 0))
	Layout.safe_override = safe
	panel.theme = large
	panel.confirmation.get_node("Screen").theme = large
	return safe


func restore() -> void:
	Layout.safe_override = Rect2()
	panel.theme = THEME
	panel.confirmation.get_node("Screen").theme = THEME


## Every button and slider of a row can be scrolled wholly into the list.
func check_reachable(rows: Array, scroll: ScrollContainer, at: String) -> void:
	for row: Fields.Row in rows:
		for control: Control in visible_controls(row, ["BaseButton", "Slider"]):
			scroll.ensure_control_visible(control)
			await process_frame
			var view := scroll.get_global_rect().grow(panel.get_node("SafeArea").scale.y + 1)
			check(view.encloses(control.get_global_rect()), "%s %s of %s is reachable: %s in %s" % [
					at, control.accessibility_name, row.title.text, control.get_global_rect(), view])


## Preset names longer than the row, as one button, segments and a stepper.
func long_presets(window: Vector2i, language: String) -> void:
	var words: Array = LANGUAGES[language]
	for count: int in [1, 2, 3, 4]:
		var data := limit_definitions(language)
		data.presets = []
		for index: int in count:
			# The longest name a preset can have.
			var label := "%d %s %s %s" % [index, words[1][3], words[0][index], words[0][index]]
			data.presets.append({"id": "p%d" % index, "label": label.left(24), "values": {"performance_1": 3 + index}})
		enlarge(window, doubled())
		var attempt := attempt_for(data)
		var fields := await open(attempt)
		panel.show_page(fields.first_page())
		for i: int in 3:
			await process_frame
		var at := "%dx%d %s %d long presets" % [window.x, window.y, language, count]
		var scroll: ScrollContainer = panel.get_node("%ProfileScroll")
		var row: Fields.Row = fields.page_rows()[0]
		check(row.title.text == "Preset", "%s preset row" % at)
		check_text(row, at)
		check_apart([row.title, row.control], at)
		check_apart(row.control.get_children(), at)
		await check_reachable([row], scroll, at)
		if count > 3:
			# A preset is chosen, so the stepper shows its long name.
			(row.control.get_node("Next") as Button).pressed.emit()
			panel.confirmation.get_ok_button().pressed.emit()
			for i: int in 3:
				await process_frame
			check_text(row, at + " chosen")
			await check_reachable([row], scroll, at + " chosen")
		done(attempt)
		restore()


func held(code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	event.echo = true
	root.push_input(event)


## Keys and buttons that work the panel, closing it included, never reach the game.
func nothing_reaches_the_game() -> void:
	await resize(SIZES[0])
	panel.hide()
	var entry := EntryScene.instantiate()
	entry.announcements.port = 0
	root.add_child(entry)
	entry._hosts.dismiss()
	entry._hosts.hide()
	var own := panel
	panel = entry._panel
	var attempt := attempt_for(short_definitions())
	entry._attempt = attempt
	entry._playing = true
	var ways := {
		"B": [func() -> void: pad(JOY_BUTTON_B, true), func() -> void: pad(JOY_BUTTON_B, false)],
		"Escape": [func() -> void: push_key(KEY_ESCAPE, true), func() -> void: push_key(KEY_ESCAPE, false)],
		"A on Resume": [func() -> void:
			panel.get_node("%Resume").grab_focus()
			pad(JOY_BUTTON_A, true), func() -> void: pad(JOY_BUTTON_A, false)],
		"Enter on Resume": [func() -> void:
			panel.get_node("%Resume").grab_focus()
			push_key(KEY_ENTER, true), func() -> void: push_key(KEY_ENTER, false)],
		"Space on Resume": [func() -> void:
			panel.get_node("%Resume").grab_focus()
			push_key(KEY_SPACE, true), func() -> void: push_key(KEY_SPACE, false)],
		"system Back": [func() -> void: entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST), func() -> void: pass],
	}
	for way: String in ways:
		entry._toggle_panel()
		await process_frame
		for button: JoyButton in [JOY_BUTTON_DPAD_DOWN, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_DPAD_LEFT,
				JOY_BUTTON_DPAD_UP, JOY_BUTTON_RIGHT_SHOULDER, JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_X]:
			tap(button)
		for code: Key in [KEY_DOWN, KEY_UP, KEY_TAB, KEY_A]:
			key(code)
		tilt(JOY_AXIS_LEFT_Y, 1.0)
		tilt(JOY_AXIS_LEFT_Y, 0.0)
		tilt(JOY_AXIS_TRIGGER_LEFT, 1.0)
		tilt(JOY_AXIS_TRIGGER_LEFT, 0.0)
		check(panel.visible and attempt.forwarded.is_empty(), "%s: nothing while open" % way)
		ways[way][0].call()
		check(not panel.visible, "%s closes the panel" % way)
		ways[way][1].call()
		check(attempt.forwarded.is_empty() and not panel.visible,
				"%s: neither the press nor its release reaches the game" % way)

	# What is pressed next does.
	tap(JOY_BUTTON_B)
	key(KEY_ENTER)
	check(attempt.forwarded.size() == 4, "a new press reaches the game: %d" % attempt.forwarded.size())
	attempt.forwarded.clear()

	# A dialog's presses, and Leave asked for from the game.
	for close: Array in [[JOY_BUTTON_B, false], [JOY_BUTTON_A, false], [JOY_BUTTON_A, true]]:
		entry._toggle_panel()
		await process_frame
		var fields: Fields = panel.get_node("%ProfileFields")
		preset(fields, "fast")
		check(panel.confirmation.visible, "a preset asks")
		if close[1]:
			panel.confirmation.get_ok_button().grab_focus()
		pad(close[0], true)
		check(not panel.confirmation.visible and panel.visible, "%s closes the dialog first" % [close])
		entry._toggle_panel()
		pad(close[0], false)
		check(attempt.forwarded.is_empty(), "%s: the release after the panel closed too: %d" % [
				close, attempt.forwarded.size()])
	for button: JoyButton in [JOY_BUTTON_B, JOY_BUTTON_A]:
		push_key(KEY_ESCAPE, true)
		push_key(KEY_ESCAPE, false)
		check(panel.confirmation.visible and not panel.visible, "Escape asks to leave")
		tap(button)
		check(not panel.confirmation.visible and attempt.forwarded.is_empty(), "and the pad answers Cancel")

	# A tilt that began in the panel is the panel's until the stick is centred.
	entry._toggle_panel()
	await process_frame
	tilt(JOY_AXIS_LEFT_Y, 0.8)
	tap(JOY_BUTTON_B)
	tilt(JOY_AXIS_LEFT_Y, 1.0)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	check(not panel.visible and attempt.forwarded.is_empty(), "a held tilt stays out of the game")
	tilt(JOY_AXIS_LEFT_Y, 1.0)
	tilt(JOY_AXIS_LEFT_Y, 0.0)
	check(attempt.forwarded.size() == 2, "the next one does not: %d" % attempt.forwarded.size())
	attempt.forwarded.clear()

	# Also one that began in a dialog, and a trigger's, each on its own gamepad.
	for axis: JoyAxis in [JOY_AXIS_LEFT_Y, JOY_AXIS_LEFT_X, JOY_AXIS_RIGHT_Y, JOY_AXIS_RIGHT_X,
			JOY_AXIS_TRIGGER_LEFT, JOY_AXIS_TRIGGER_RIGHT]:
		for asked: String in ["panel", "leave", "none"]:
			if asked == "leave":
				push_key(KEY_ESCAPE, true)
				push_key(KEY_ESCAPE, false)
			else:
				entry._toggle_panel()
				await process_frame
				if asked == "panel":
					preset(panel.get_node("%ProfileFields"), "smooth")
			check(panel.confirmation.visible == (asked != "none"), "%s: asking" % asked)
			# On Resume a sideways tilt changes no value.
			if asked == "none":
				panel.get_node("%Resume").grab_focus()
			tilt(axis, 0.8)
			if asked != "none":
				tap(JOY_BUTTON_B)
			if asked != "leave":
				tap(JOY_BUTTON_B)
			check(not panel.visible and not panel.confirmation.visible, "%s: both closed" % asked)
			tilt(axis, 1.0)
			tilt(axis, 0.5)
			check(attempt.forwarded.is_empty(), "%s axis %d: a held tilt stays out of the game: %d" % [
					asked, axis, attempt.forwarded.size()])
			tilt(axis, 1.0, 1)
			check(attempt.forwarded.size() == 1, "%s axis %d: another gamepad's is the game's" % [asked, axis])
			tilt(axis, 0.0, 1)
			attempt.forwarded.clear()
			tilt(axis, 0.0)
			tilt(axis, 1.0)
			tilt(axis, 0.0)
			check(attempt.forwarded.size() == 2, "%s axis %d: centred, the next one is too: %d" % [
					asked, axis, attempt.forwarded.size()])
			attempt.forwarded.clear()

	# A gamepad that reports B as Back too does one thing with one press.
	entry._toggle_panel()
	await process_frame
	pad(JOY_BUTTON_B, true)
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not panel.visible, "B's Back does not open the panel again")
	pad(JOY_BUTTON_B, false)
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(panel.visible, "a later Back opens it")
	preset(panel.get_node("%ProfileFields"), "smooth")
	check(panel.confirmation.visible, "another preset asks")
	pad(JOY_BUTTON_B, true)
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(panel.visible and not panel.confirmation.visible, "nor does the dialog's B close the panel")
	pad(JOY_BUTTON_B, false)
	entry._toggle_panel()

	# The repeats of a key that closed the panel stay out of the game too.
	attempt.forwarded.clear()
	for code: Key in [KEY_ESCAPE, KEY_ENTER, KEY_SPACE]:
		entry._toggle_panel()
		await process_frame
		panel.get_node("%Resume").grab_focus()
		push_key(code, true)
		held(code)
		held(code)
		push_key(code, false)
		check(not panel.visible and not panel.confirmation.visible and attempt.forwarded.is_empty(),
				"%s held after closing does nothing more" % OS.get_keycode_string(code))
	push_key(KEY_ESCAPE, true)
	held(KEY_ESCAPE)
	check(panel.confirmation.visible, "a held Escape asks to leave and waits")
	push_key(KEY_ESCAPE, false)
	panel.confirmation.dismiss()
	attempt.forwarded.clear()

	# Releases are lost while the app is away, so what was held is forgotten.
	for away: int in [Node.NOTIFICATION_APPLICATION_FOCUS_OUT, Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT,
			Node.NOTIFICATION_APPLICATION_PAUSED]:
		entry._toggle_panel()
		await process_frame
		tilt(JOY_AXIS_LEFT_Y, 0.8)
		pad(JOY_BUTTON_B, true)
		leave_and_return(away)
		entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
		check(panel.visible, "%d: Back works after a lost B release" % away)
		entry._toggle_panel()
		tilt(JOY_AXIS_LEFT_Y, 1.0)
		check(attempt.forwarded.size() == 1, "%d: and the next tilt is the game's: %d" % [
				away, attempt.forwarded.size()])
		tilt(JOY_AXIS_LEFT_Y, 0.0)
		attempt.forwarded.clear()

		entry._toggle_panel()
		await process_frame
		preset(panel.get_node("%ProfileFields"), "smooth")
		pad(JOY_BUTTON_B, true)
		leave_and_return(away)
		entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
		check(not panel.visible, "%d: and after the dialog's" % away)

		entry._toggle_panel()
		await process_frame
		pad(JOY_BUTTON_DPAD_DOWN, true)
		leave_and_return(away)
		var at := row_name()
		await wait(0.8)
		check(row_name() == at, "%d: a lost direction stops repeating: %s, %s" % [away, at, row_name()])
		entry._toggle_panel()
		attempt.forwarded.clear()

	entry._attempt = null
	entry._playing = false
	attempt.profile.shutdown()
	attempt.profile.free()
	attempt.view.free()
	attempt.free()
	panel = own
	entry.queue_free()
	await process_frame


func leave_and_return(away: int) -> void:
	root.propagate_notification(away)
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)


func push_key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = pressed
	root.push_input(event)
