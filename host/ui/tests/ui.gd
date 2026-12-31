extends SceneTree

const Dialog := preload("res://couch_host_ui/dialog.gd")
const Scene := preload("res://couch_host_ui/dialog.tscn")
const Palette := preload("res://couch_host_ui/palette.gd")
const Sections := preload("res://couch_host_ui/sections.gd")
const LanguagesTests := preload("res://tests/languages.gd")
const PagesTests := preload("res://tests/pages.gd")
const PlayersTests := preload("res://tests/players.gd")
const EXAMPLES := "res://tests/examples/"
# A consuming game's look, passed through the public option for the picture run.
const SAMPLE_LOOK := {
	"ground": "#0A0C11", "surface": "#1D212C", "raised": "#2A3040", "text": "#FFF3DC",
	"muted": "#B3AC9F", "accent": "#24717F", "mark": "#EFC851", "link": "#8FCBD6",
	"warn": "#F0AA4E", "good": "#8DCB83", "focus": "#FFF3DC", "danger": "#FF9A8B",
	"on-accent": "#ffffff", "warn-back": "#4A3416",
}
# Reference layouts, in pixels at unit 1, from the four design sizes.
const LAYOUTS := [
	[Vector2(1920, 1080), Rect2(24, 24, 884, 1032), Rect2(932, 24, 964, 1032)],
	[Vector2(1680, 1260), Rect2(24, 172, 768, 916), Rect2(816, 24, 840, 1212)],
	[Vector2(1728, 1080), Rect2(24, 58, 816, 964), Rect2(864, 24, 840, 1032)],
	[Vector2(2580, 1080), Rect2(236, 24, 884, 1032), Rect2(1144, 24, 1200, 1032)],
]
const EXAMPLE_COUNTS := {"networks": 4, "ways": 6, "code": 5, "players": 6,
	"textures": 7, "mods": 4, "couch_play": 4, "notices": 4}

var passed := 0
var failed := 0


func _initialize() -> void:
	call_deferred("_run")


func check(name: String, ok: bool) -> void:
	print("CHECK ", name, " ", "ok" if ok else "FAIL")
	if ok:
		passed += 1
	else:
		failed += 1


func example(name: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(EXAMPLES + name + ".json"))
	return parsed if parsed is Dictionary else {}


func _fill(dialog: Dialog) -> void:
	for name in ["networks-list", "ways-ready", "code-ready", "players-empty", "textures-none", "mods-all"]:
		var data := example(name)
		dialog.update(data.section, data.value)


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if not args.is_empty() and args[0] == "--picture":
		await _picture(args[1], Vector2i(int(args[2]), int(args[3])), args[4], args[5], args[6] if args.size() > 6 else "en")
		return
	var parent := Control.new()
	root.add_child(parent)
	parent.size = Vector2(1920, 1080)
	if "--languages-only" in args:
		await LanguagesTests.new(self).run(parent)
		print("RESULT ", passed, " passed, ", failed, " failed, 0 skipped")
		quit(0 if failed == 0 else 1)
		return
	if "--pages-only" in args:
		await PagesTests.new(self).run(parent)
		print("RESULT ", passed, " passed, ", failed, " failed, 0 skipped")
		quit(0 if failed == 0 else 1)
		return
	if "--players-only" in args:
		await PlayersTests.new(self).run(parent)
		print("RESULT ", passed, " passed, ", failed, " failed, 0 skipped")
		quit(0 if failed == 0 else 1)
		return
	var dialog: Dialog = Scene.instantiate()
	dialog.setup({"internet": true})
	parent.add_child(dialog)
	await process_frame
	check("initially-hidden", not dialog.visible)
	# The fixtures live in the test project, outside the UI pack. Older Godot
	# versions enumerate only packed directories through res:// after a mount.
	var examples := DirAccess.get_files_at(ProjectSettings.globalize_path(EXAMPLES))
	var counts: Dictionary = {}
	for filename in examples:
		if not filename.ends_with(".json"):
			continue
		var fixture := example(filename.get_basename())
		var section: String = fixture.get("section", "")
		if section.is_empty():
			check(filename, false)
			continue
		counts[section] = counts.get(section, 0) + 1
		dialog.update(section, fixture.value)
		check(filename, dialog.sections.values.has(section) and dialog.sections.values[section] == fixture.value)
	check("example-coverage", counts == EXAMPLE_COUNTS)
	check("all-sections", counts.size() == Sections.SHAPES.size())

	var known: Dictionary = example("networks-list").value
	var copy: Dictionary = known.duplicate(true)
	copy["future"] = "ignored"
	copy.entries[0]["future"] = true
	dialog.update("networks", copy)
	check("unknown-fields", dialog.sections.values.networks == known)
	copy.entries[0].title = "Changed in caller"
	check("owned-snapshot", dialog.sections.values.networks == known)
	dialog.update("future", {"x": 1})
	check("unknown-section", not dialog.sections.values.has("future"))
	# The warning here is intentional. A nested wrong type must preserve the whole old section.
	copy.entries[0].recommended = "yes"
	dialog.update("networks", copy)
	check("wrong-type-preserves-section", dialog.sections.values.networks == known)
	var defaults: Dialog = Scene.instantiate()
	defaults.update("networks", known)
	check("internet-off-by-default", defaults._join_data("networks").entries.size() == 6)
	defaults.free()
	var solo: Dialog = Scene.instantiate()
	parent.add_child(solo)
	solo.update("couch_play", example("couch_play-off").value)
	solo.update("mods", example("mods-all").value)
	solo.open()
	check("couch-play-first", solo.selected_page == "couch_play" and solo.pages.size() == 2)
	solo.close()
	await process_frame

	# Contrast is checked for each foreground/background combination used by the frame and cards.
	check("default-contrast", Palette.contrast_failures().is_empty())
	var contrast := Palette.contrast_failures({"text": Color("#14222a")})
	check("bad-custom-contrast", contrast.size() >= 1)
	check("partial-look", Palette.resolve({"ground": Color.BLACK}).muted == Palette.DEFAULTS.muted)
	for filename in DirAccess.get_files_at("res://couch_host_ui/icons"):
		if not filename.ends_with(".png"):
			continue
		var texture := dialog.icon_texture(filename.get_basename())
		check("icon-" + filename, texture != null and texture.get_size() == Vector2(96, 96)
			and texture.get_image().has_mipmaps())

	dialog.update("couch_play", example("couch_play-unavailable").value)
	_fill(dialog)
	var commands: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: commands.append(name))
	dialog.open()
	check("opened-command", commands == ["opened"] and dialog.visible)
	check("rail-pages", dialog.pages.size() == 3 and dialog.pages[0].id == "players"
		and dialog.pages[1].id == "textures" and dialog.pages[2].id == "mods")
	check("closed-network-caption", (dialog.network_selector.get_node("Line") as Label).text == "192.168.1.20")
	dialog._choose_page("textures")
	for layout in LAYOUTS:
		await _check_layout(parent, dialog, layout, 1.0)
	await _check_layout(parent, dialog, LAYOUTS[2], 20.0 / 27.0)
	check("resize-keeps-page", dialog.selected_page == "textures" and dialog.heading.text == "Phone textures")
	check("resize-keeps-data", dialog.sections.values.code == example("code-ready").value)
	dialog.close()
	check("closed-command", commands == ["opened", "closed"] and not dialog.visible)
	await process_frame
	check("freed-on-close", not is_instance_valid(dialog))
	await _check_join(parent)
	await _check_kit(parent)
	await _check_fonts(parent)
	await _check_input(parent)
	await _check_places(parent)
	await _check_dialog_interactions(parent)
	await _check_live_updates(parent)
	await _check_live_content(parent)
	await PlayersTests.new(self).run(parent)
	await PagesTests.new(self).run(parent)
	await LanguagesTests.new(self).run(parent)
	print("RESULT ", passed, " passed, ", failed, " failed, 0 skipped")
	quit(0 if failed == 0 else 1)


func _check_layout(parent: Control, dialog: Dialog, layout: Array, factor: float) -> void:
	var available: Vector2 = layout[0] * factor
	var join: Rect2 = layout[1]
	var panel: Rect2 = layout[2]
	parent.size = available
	await process_frame
	var suffix := "%dx%d" % [int(available.x), int(available.y)]
	check("unit-" + suffix, is_equal_approx(dialog.unit, factor))
	check("left-" + suffix, _rect_close(dialog.left.get_rect(), join, factor))
	check("panel-" + suffix, _rect_close(dialog.panel.get_rect(), panel, factor))
	check("code-" + suffix, _rect_close(dialog.code_panel.get_rect(), Rect2(0, 92, join.size.x, join.size.x), factor))
	var selector_height := maxf(78, maxf(
		dialog.network_selector.get_node("Title").get_minimum_size().y + dialog.network_selector.get_node("Line").get_minimum_size().y,
		dialog.way_selector.get_node("Title").get_minimum_size().y + dialog.way_selector.get_node("Line").get_minimum_size().y) / factor)
	check("selectors-" + suffix,
		_rect_close(dialog.network_selector.get_rect(), Rect2(0, 0, (join.size.x - 16) / 2, selector_height), factor)
		and _rect_close(dialog.way_selector.get_rect(), Rect2((join.size.x + 16) / 2, 0, (join.size.x - 16) / 2, selector_height), factor))
	check("address-" + suffix, _rect_close(dialog.address_panel.get_rect(), Rect2(0, join.size.x + 102, join.size.x, 46), factor))
	check("rail-" + suffix, _rect_close(dialog.rail.get_rect(), Rect2(0, 0, 240, panel.size.y), factor))
	check("page-" + suffix, _rect_close(dialog.page.get_rect(), Rect2(240, 0, panel.size.x - 240, panel.size.y), factor)
		and _rect_close(dialog.page_body.get_rect(), Rect2(34, 94, panel.size.x - 308, panel.size.y - 120), factor))
	check("unscaled-" + suffix, _unscaled(dialog) and dialog.heading.get_theme_font_size("font_size") == roundi(36 * factor))


func _rect_close(actual: Rect2, reference: Rect2, factor: float) -> bool:
	return actual.position.distance_to(reference.position * factor) < 0.02 \
		and actual.size.distance_to(reference.size * factor) < 0.02


func _unscaled(node: Node) -> bool:
	if node is Control and (node as Control).scale != Vector2.ONE:
		return false
	for child in node.get_children():
		if not _unscaled(child):
			return false
	return true


func _five_mods() -> Dictionary:
	var mods: Dictionary = example("mods-partial").value
	mods.entries[0].on = true
	mods.entries[0].line = "On"
	mods.entries.insert(1, {"id": "glow", "name": "Card Glow", "on": false, "locked": false, "line": "Off, players do not see it"})
	mods.entries.append({"id": "events", "name": "New Events", "on": true, "locked": true, "line": "Changes the game, so everybody needs it"})
	mods.loaded = 4
	mods.total = 5
	return mods


func _picture(path: String, dimensions: Vector2i, kind: String, look: String, language: String) -> void:
	root.size = dimensions
	var backdrop := ColorRect.new()
	backdrop.color = Color("#3a1210") if look == "sample" else Color("#26323a")
	root.add_child(backdrop)
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var dialog: Dialog = Scene.instantiate()
	dialog.setup({"language": language})
	if look == "sample":
		dialog.setup({"look": SAMPLE_LOOK})
	backdrop.add_child(dialog)
	_fill(dialog)
	var networks: Dictionary = example("networks-list").value
	networks.entries = [networks.entries[1], networks.entries[2], networks.entries[3], networks.entries[5]]
	networks.entries[0].line = "192.168.0.89"
	networks.entries[1].line = "192.168.0.112"
	networks.entries[3].line = "gamepc.local, not found by every phone"
	dialog.update("networks", networks)
	var ways: Dictionary = example("ways-ready").value
	ways.entries = [ways.entries[0], ways.entries[3], ways.entries[1], ways.entries[2]]
	ways.entries[1].line = "Needs an internet connection"
	ways.entries[1].enabled = true
	ways.entries[1].reason = ""
	dialog.update("ways", ways)
	var code: Dictionary = example("code-ready").value
	code.address = "http://192.168.100.189:14452/"
	code.copy = code.address
	dialog.update("code", code)
	if kind == "players":
		var players: Dictionary = example("players-problem").value
		players.people[2].name = "Ana"
		players.people[2].line = "In the lobby"
		players.people[2].devices[0].step = 6
		players.problems[0].line = "192.168.0.112, 2 min ago"
		players.problems[0].text = "Windows is probably blocking the game. Windows will ask you to confirm the change."
		players.problems[0].advice = ""
		for i in 6:
			var problem: Dictionary = example("players-solved").value.solved[0]
			problem.id = "solved%d" % i
			players.solved.append(problem)
		dialog.update("players", players)
		dialog.update("textures", example("textures-ready").value)
		dialog.update("mods", example("mods-partial").value)
	elif kind == "phone-joined":
		var players: Dictionary = example("players-playing").value
		players.people.resize(2)
		players.people[0].line = "In the lobby"
		players.people[1].line = "Textures not prepared"
		players.people[1].warn = true
		players.people[1].devices[0].step = 6
		dialog.update("players", players)
		var textures: Dictionary = example("textures-none").value
		textures.phones = [{"name": "Leo", "kind": "phone"}]
		dialog.update("textures", textures)
	if kind in ["textures", "textures-failed", "mods"]:
		dialog.update("players", example("players-playing").value)
		dialog.update("textures", example("textures-running" if kind == "textures" else "textures-failed" if kind == "textures-failed" else "textures-ready").value)
		if kind == "mods":
			dialog.update("mods", _five_mods())
	elif kind == "solo":
		dialog.setup({"solo": true})
		dialog.update("couch_play", example("couch_play-off").value)
		dialog.update("code", example("code-off").value)
	dialog.set_pointer(true)
	dialog.open()
	if kind in ["textures", "textures-failed", "mods"]:
		dialog._choose_page("textures" if kind == "textures-failed" else kind)
	elif kind == "help":
		dialog._show_help()
	if kind in ["networks", "ways"]:
		dialog._open_list(kind)
	for frame in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	var picture := root.get_texture().get_image()
	if picture.get_size() != dimensions:
		printerr("Picture size ", picture.get_size(), " expected ", dimensions)
		quit(1)
		return
	var status := picture.save_png(path)
	print("PICTURE ", path, " ", picture.get_size(), " status=", status)
	quit(0 if status == OK else 1)


func _check_join(parent: Control) -> void:
	var dialog: Dialog = Scene.instantiate()
	parent.add_child(dialog)
	var sent: Array[Dictionary] = []
	dialog.command.connect(func(name: String, args: Dictionary) -> void: sent.append({"name": name, "args": args}))
	_fill(dialog)
	dialog.open()
	await process_frame
	var mark := dialog.rail.get_node("players/Mark") as Control
	check("rail-mark-full-height", mark.position == Vector2.ZERO and is_equal_approx(mark.size.y, 150 * dialog.unit))
	check("network-internet-filtered", dialog._join_data("networks").entries.size() == 6)
	dialog.network_selector.pressed.emit()
	check("network-list-open", dialog._list_section == "networks" and dialog._dropdown.visible)
	var rows := dialog._list_entries
	var expected: Array = dialog._join_data("networks").entries
	var ids: Array[String] = []
	for row in rows:
		ids.append(row.get_meta("entry").id)
	check("network-order-N1-N3", ids == ["fixed", "lan", "wifi", "vpn", "other", "name"] and rows.size() == expected.size())
	check("recommended-open-only-N4", (rows[1].get_node("Line") as Label).text == "192.168.1.20, recommended"
		and (dialog.network_selector.get_node("Line") as Label).text == "192.168.1.20")
	check("chosen-mark", rows[1].has_node("Chosen") and not rows[2].has_node("Chosen"))
	var warning: Dictionary = rows[5].get_meta("tip")
	check("warning-selectable-N9", warning.text == expected[5].warning and not rows[5].disabled
		and (rows[5].get_node("Line") as Label).get_theme_color("font_color") == dialog.colours.warn)
	check("network-tips-N10", rows[1].get_meta("tip").text != rows[2].get_meta("tip").text
		and rows[2].get_meta("tip").text != rows[3].get_meta("tip").text)
	rows[5].mouse_entered.emit()
	check("network-tip-from-mod", dialog._network_tip({"kind": "other", "tip": "Pick another."}) == "Pick another."
		and dialog._network_tip({"kind": "other", "tip": "Pick another.", "warning": "No."}) == "No.")
	check("tip-shown-Q9", is_instance_valid(dialog._tip) and dialog._tip_owner == rows[5])
	var tip_rect := dialog._tip.get_global_rect()
	check("tip-inside-screen", dialog.get_global_rect().encloses(tip_rect))
	rows[5].mouse_exited.emit()
	check("tip-hidden-on-exit", dialog._tip == null)
	var old_network: String = dialog.sections.values.networks.chosen
	rows[5].pressed.emit()
	check("choose-network-command", sent.back() == {"name": "choose_network", "args": {"id": "name"}})
	check("selection-owned-by-caller-N5-N7", dialog._list_section.is_empty() and dialog.sections.values.networks.chosen == old_network)
	var networks: Dictionary = example("networks-list").value
	networks.chosen = "wifi"
	dialog.update("networks", networks)
	check("returned-selection-shown", (dialog.network_selector.get_node("Title") as Label).text == "Wi-Fi")
	dialog._open_list("networks")
	dialog.update("networks", networks)
	check("unchanged-update-keeps-list", dialog._list_section == "networks")
	networks.entries[2].line = "192.168.1.25"
	dialog.update("networks", networks)
	check("changed-list-closes-U6-N8", dialog._list_section.is_empty() and dialog.sections.values.networks.chosen == "wifi")
	dialog.update("networks", example("networks-empty").value)
	dialog.update("code", {})
	check("no-host-N11", (dialog.network_selector.get_node("Title") as Label).text == dialog.text("network.empty")
		and dialog._code_message.text == dialog.text("network.no_code") and not dialog._qr.visible and not dialog._copy.visible)
	_fill(dialog)
	dialog.way_selector.pressed.emit()
	rows = dialog._list_entries
	check("ways-list-flat", rows.size() == 5)
	check("way-disabled-focus-M9-M10", rows[3].focus_mode == Control.FOCUS_ALL and not rows[3].disabled
		and rows[3].get_meta("tip").text == "This network cannot reach the website.")
	var before := sent.size()
	rows[3].pressed.emit()
	check("disabled-way-no-command", sent.size() == before and dialog._list_section == "ways")
	rows[4].focus_entered.emit()
	check("disabled-focus-tip", dialog._tip_owner == rows[4])
	rows[4].focus_exited.emit()
	check("focus-exit-hides-tip", dialog._tip == null)
	rows[1].pressed.emit()
	check("choose-way", sent.back() == {"name": "choose_way", "args": {"id": "domain"}})
	var preparing: Dictionary = example("ways-preparing").value
	preparing.entries[1].line = "https://192.168.1.20:14452/"
	dialog.update("ways", preparing)
	dialog.update("code", example("code-preparing").value)
	check("preparing-way-future-address-M7", (dialog.way_selector.get_node("Line") as Label).text == preparing.entries[1].line
		and not dialog._qr.visible and not dialog._copy.visible)
	dialog.update("ways", example("ways-problem").value)
	check("kept-unavailable-way-M11-M16", dialog.sections.values.ways.chosen == "site"
		and (dialog.way_selector.get_node("Title") as Label).text == "Website"
		and dialog.way_selector.get_meta("tip").text == "This network cannot reach the website.")
	dialog._open_list("ways")
	rows = dialog._list_entries
	var setup := rows[2].get_node("Setup") as Control
	dialog._button_part(setup).activate()
	check("setup-way-M12-M14", sent.back() == {"name": "setup_way", "args": {"id": "secure"}} and dialog._list_section.is_empty())
	var blocked_setup: Dictionary = example("ways-problem").value
	blocked_setup.entries[3].setup = {"text": "Fix setup"}
	dialog.update("ways", blocked_setup)
	dialog._open_list("ways")
	var fix_setup := dialog._list_entries[3].get_node("Setup") as Control
	dialog._button_part(fix_setup).activate()
	check("disabled-way-setup-command", sent.back() == {"name": "setup_way", "args": {"id": "site"}})
	dialog.update("ways", example("ways-setup").value)
	networks = example("networks-list").value
	networks.chosen = "fixed"
	dialog.update("networks", networks)
	dialog._open_list("ways")
	check("chosen-way-setup-present", dialog._list_entries[2].has_node("Setup") and dialog._list_entries[2].has_node("Chosen"))
	dialog._close_list()
	for state in ["preparing", "setup", "problem", "off"]:
		var values: Dictionary = example("code-" + state).value
		dialog.update("code", values)
		check("code-state-M7-M8-" + state, not dialog._qr.visible and not dialog._copy.visible
			and dialog._code_title.text == values.title and dialog._code_message.text == values.message
			and dialog._code_text.text == values.text)
		if values.action != null:
			dialog._button_part(dialog._code_action).activate()
			check("code-action-" + state, sent.back() == {"name": "code_action", "args": {"id": values.action.id}})
	_fill(dialog)
	var code: Dictionary = example("code-ready").value
	var tex := dialog._qr.texture.get_image()
	var count: int = code.rows.size()
	var pixels_correct := tex.get_size() == Vector2i(count + 8, count + 8)
	for y in tex.get_height():
		for x in tex.get_width():
			var black: bool = x >= 4 and x < count + 4 and y >= 4 and y < count + 4 and code.rows[y - 4][x - 4] == "1"
			pixels_correct = pixels_correct and tex.get_pixel(x, y) == (Color.BLACK if black else Color.WHITE)
	check("qr-quiet-zone-and-data-Q1", pixels_correct and not tex.has_mipmaps()
		and dialog._qr.texture_filter == CanvasItem.TEXTURE_FILTER_NEAREST)
	code.address = "a".repeat(300)
	code.copy = "full address and data"
	dialog.update("code", code)
	networks = example("networks-list").value
	networks.entries[1].title = "W".repeat(60)
	dialog.update("networks", networks)
	dialog._open_list("networks")
	var join_layouts: Array = LAYOUTS.duplicate()
	join_layouts.append([Vector2(1280, 800)])
	for layout in join_layouts:
		parent.size = layout[0]
		await process_frame
		var suffix := "%dx%d" % [parent.size.x, parent.size.y]
		var module_pixels := dialog._qr.size.x / tex.get_width()
		check("whole-qr-modules-" + suffix, module_pixels == floorf(module_pixels) and module_pixels > 0
			and dialog._qr.global_position == dialog._qr.global_position.floor()
			and dialog.code_panel.get_global_rect().encloses(dialog._qr.get_global_rect()))
		var title := dialog.network_selector.get_node("Title") as Label
		var line := dialog.network_selector.get_node("Line") as Label
		check("closed-long-name-" + suffix, title.text.length() == 60
			and title.text_overrun_behavior == TextServer.OVERRUN_TRIM_ELLIPSIS
			and line.text_overrun_behavior == TextServer.OVERRUN_TRIM_ELLIPSIS
			and dialog.network_selector.get_global_rect().encloses(title.get_global_rect()))
		var open_title := dialog._list_entries[1].get_node("Title") as Label
		check("open-long-name-" + suffix, open_title.text == title.text
			and open_title.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING
			and open_title.get_line_count() > 1 and open_title.get_visible_line_count() == open_title.get_line_count()
			and dialog._list_entries[1].get_global_rect().encloses(open_title.get_global_rect()))
		check("long-address-" + suffix, dialog._address.text.length() == 300
			and dialog._address.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING
			and dialog._address.get_visible_line_count() == dialog._address.get_line_count()
			and dialog.address_panel.get_global_rect().encloses(dialog._address.get_global_rect())
			and not dialog._copy.get_global_rect().intersects(dialog._address.get_global_rect())
			and not dialog._copy.get_global_rect().intersects(dialog._help.get_global_rect()))
		check("list-contained-" + suffix, dialog.get_global_rect().encloses(dialog._dropdown.get_global_rect()))
	dialog._close_list()
	var many: Dictionary = example("networks-list").value
	for index in range(10):
		var entry: Dictionary = many.entries[1].duplicate(true)
		entry.id = "adapter%d" % index
		many.entries.append(entry)
	dialog.update("networks", many)
	dialog._open_list("networks")
	await process_frame
	await process_frame
	var scrollbar := dialog._dropdown_scroll.get_v_scroll_bar()
	check("long-network-list-scrolls", scrollbar.visible and scrollbar.max_value > scrollbar.page
		and dialog._list_entries.size() == 16)
	dialog._close_list()
	dialog._button_part(dialog._copy).activate()
	check("copy-payload-Q4-Q5", sent.back() == {"name": "copy", "args": {"text": "full address and data"}})
	dialog.copied(true)
	var feedback := dialog._copy.get_node("Result") as TextureRect
	check("copy-good-Q6", feedback.visible and feedback.modulate == dialog.colours.good
		and dialog._copy_timer.wait_time == 1.5)
	dialog.copied(false)
	check("copy-failure-Q6", feedback.visible and feedback.modulate == dialog.colours.danger)
	await create_timer(1.6).timeout
	check("copy-feedback-expires-Q6", not feedback.visible and dialog._copy_result.is_empty())
	dialog.copied(true)
	code.address = "new address"
	dialog.update("code", code)
	check("copy-feedback-reset-Q6", not feedback.visible)
	check("copy-tip-Q7", not dialog._copy.get_meta("tip").text.is_empty())
	if "accessibility_name" in dialog._copy:
		check("accessible-L4-L5", dialog._copy.get("accessibility_name") == dialog.text("copy")
			and not str(dialog.network_selector.get("accessibility_name")).is_empty())
	else:
		check("accessible-4.1-fallback", dialog._copy.focus_mode == Control.FOCUS_ALL
			and dialog.network_selector.focus_mode == Control.FOCUS_ALL)
	var notices: Array = []
	for tone in ["info", "warn", "error"]:
		notices.append(example("notices-" + tone).value[0])
	dialog.update("notices", notices)
	await process_frame
	check("notices-first-page-Q8-U6", dialog._notice_scroll.visible and dialog._notice_stack.get_child_count() == 3)
	for i in notices.size():
		var card := dialog._notice_stack.get_child(i)
		var actions := card.get_child(0).get_node("Actions")
		var main := actions.get_child(0) as Control
		check("notice-role-" + str(i), card.get_meta("tone") == notices[i].tone
			and main.get_meta("button_role") == "main")
		dialog._button_part(main).activate()
		check("notice-command-" + str(i), sent.back() == {"name": "notice_action",
			"args": {"id": notices[i].id, "action": notices[i].actions[0].id}})
	dialog._choose_page("textures")
	check("notices-only-first-page", not dialog._notice_stack.visible and dialog._notice_scroll.visible)
	dialog._show_help()
	check("help-frame", dialog._help_open and dialog.heading.text == dialog.text("help"))
	dialog._hide_help()
	check("help-restores-page", dialog.selected_page == "textures" and dialog.heading.text == "Phone textures")
	dialog.close()
	await process_frame


func _check_kit(parent: Control) -> void:
	var dialog: Dialog = Scene.instantiate()
	parent.add_child(dialog)
	var made: Array[Dictionary] = []
	var tips: Array[Dictionary] = []
	var factory := func(role: String, caption: String) -> Variant:
		var button := Button.new()
		button.text = caption
		made.append({"role": role, "control": button})
		if role != "main":
			return button
		return {"control": button,
			"on_pressed": func(handler: Callable) -> void: button.pressed.connect(handler),
			"set_state": func(state: Dictionary) -> void:
				button.text = state.text
				button.disabled = state.disabled or state.busy}
	var tip := func(owner: Control, title: String, description: String) -> void:
		tips.append({"owner": owner, "title": title, "text": description})
	_fill(dialog)
	var code: Dictionary = example("code-off").value
	dialog.update("code", code)
	dialog.setup({"make_button": factory, "show_tip": tip})
	check("kit-keeps-code-action", dialog.sections.values.code == code and is_instance_valid(dialog._code_action))
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.open()
	await process_frame
	check("kit-base-button-used", made.any(func(item: Dictionary) -> bool: return item.control == dialog.close_button)
		and not dialog._button_part(dialog.close_button).builtin)
	check("kit-dictionary-used", made.any(func(item: Dictionary) -> bool: return item.control == dialog._code_action and item.role == "main"))
	var button := dialog._code_action as Button
	var part := dialog._button_part(button)
	part.set_state(false, true, "Busy")
	button.pressed.emit()
	check("kit-busy-guard", button.disabled and sent == ["opened"])
	part.set_state(true, false, "Disabled")
	button.pressed.emit()
	check("kit-disabled-guard", button.disabled and sent == ["opened"])
	part.set_state(false, false, "Ready")
	button.pressed.emit()
	part.activate()
	check("kit-one-command", sent == ["opened", "code_action"])
	dialog.network_selector.focus_entered.emit()
	check("kit-show-tip", tips.size() == 1 and tips[0].owner == dialog.network_selector)
	(dialog.close_button as Button).pressed.emit()
	await process_frame
	check("kit-close", sent == ["opened", "code_action", "closed"] and not is_instance_valid(dialog))


func _key(code: Key, pressed: bool, shift: bool = false, echo: bool = false) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = pressed
	event.shift_pressed = shift
	event.echo = echo
	return event


func _pad(button: JoyButton, pressed: bool, device: int = 0) -> InputEventJoypadButton:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.device = device
	event.pressed = pressed
	return event


func _tap_key(code: Key, shift: bool = false) -> void:
	root.push_input(_key(code, true, shift))
	root.push_input(_key(code, false, shift))


func _tap_pad(button: JoyButton, device: int = 0) -> void:
	root.push_input(_pad(button, true, device))
	root.push_input(_pad(button, false, device))


func _click(at: Vector2, during_press: Callable = Callable()) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = at
	motion.global_position = at
	root.push_input(motion, true)
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.position = at
		event.global_position = at
		event.button_index = MOUSE_BUTTON_LEFT
		event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
		event.pressed = pressed
		root.push_input(event, true)
		if pressed:
			await process_frame
			if during_press.is_valid():
				during_press.call()
			await process_frame


# The game sees events that have passed through the dialog's _input. Its hotkey system
# handles custom bindings in _unhandled_input, as a consumer using own_input=false can do.
class GameInput extends Button:
	var seen: Array[InputEvent] = []
	var dialog: Dialog
	var presses := 0

	func _ready() -> void:
		pressed.connect(func() -> void: presses += 1)

	func _input(event: InputEvent) -> void:
		if event is InputEventKey or event is InputEventJoypadButton:
			seen.append(event)

	func _unhandled_input(event: InputEvent) -> void:
		if not is_instance_valid(dialog) or not dialog.visible or not event.is_pressed():
			return
		if event is InputEventKey:
			match event.keycode:
				KEY_J: dialog.cancel()
				KEY_K, KEY_SPACE: dialog.accept()
				KEY_L: dialog.next()
				KEY_H: dialog.previous()
				_: return
			get_viewport().set_input_as_handled()
		elif event is InputEventJoypadButton and event.button_index == JOY_BUTTON_B:
			dialog.cancel()
			get_viewport().set_input_as_handled()


func _new_dialog(parent: Control, options: Dictionary = {}) -> Dialog:
	var dialog: Dialog = Scene.instantiate()
	dialog.setup(options)
	parent.add_child(dialog)
	_fill(dialog)
	return dialog


# A game's own bold font is used as it is, and a second setup replaces both fonts.
func _check_fonts(parent: Control) -> void:
	var first := Theme.new()
	first.default_font = SystemFont.new()
	first.set_font("bold_font", "RichTextLabel", SystemFont.new())
	var dialog := _new_dialog(parent, {"look": {"theme": first}})
	dialog.open()
	await process_frame
	var line: Label = dialog.network_selector.get_node("Line")
	var bold: Font = first.get_font("bold_font", "RichTextLabel")
	check("theme-bold-heading", dialog.heading.get_theme_font("font") == bold)
	check("theme-bold-selector", (dialog.network_selector.get_node("Title") as Label).get_theme_font("font") == bold)
	check("theme-regular-line", line.get_theme_font("font") == first.default_font)
	var second := Theme.new()
	second.default_font = SystemFont.new()
	dialog.setup({"look": {"theme": second}})
	await process_frame
	var thickened := dialog.heading.get_theme_font("font") as FontVariation
	check("theme-without-bold-thickens", thickened != null and thickened.base_font == second.default_font
		and thickened.variation_embolden > 0.0)
	check("theme-change-regular-line", line.get_theme_font("font") == second.default_font)
	dialog.close()
	await process_frame


func _check_input(parent: Control) -> void:
	root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
	var game := GameInput.new()
	game.size = parent.size
	parent.add_child(game)
	game.grab_focus()
	var dialog := _new_dialog(parent)
	dialog.update("textures", example("textures-ready").value)
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.update("notices", example("notices-warn").value)
	dialog.open()
	var players := dialog.rail.get_node("players") as Control
	var textures := dialog.rail.get_node("textures") as Control
	var mods := dialog.rail.get_node("mods") as Control
	check("notice-title-shown", (dialog._notice_stack.get_child(0).get_child(0).get_node("Title") as Label).visible)
	var first_action := dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0) as Control
	check("K14-rail-start", root.gui_get_focus_owner() == players)
	_tap_key(KEY_DOWN)
	check("K11-rail-down", root.gui_get_focus_owner() == textures)
	_tap_pad(JOY_BUTTON_DPAD_DOWN)
	check("K11-pad-down", root.gui_get_focus_owner() == mods)
	_tap_key(KEY_DOWN)
	check("K11-rail-wrap", root.gui_get_focus_owner() == players)
	_tap_key(KEY_RIGHT)
	check("K12-rail-to-page", root.gui_get_focus_owner() == first_action)
	_tap_key(KEY_SPACE)
	dialog.accept()
	check("K8-K23-accept-once", sent == ["opened", "notice_action"] and game.presses == 0 and game.seen.is_empty())
	await process_frame
	_tap_pad(JOY_BUTTON_A)
	check("K8-pad-accept", sent == ["opened", "notice_action", "notice_action"])
	_tap_key(KEY_DOWN)
	check("K11-page-down", root.gui_get_focus_owner() == first_action.get_parent().get_child(1))
	_tap_key(KEY_DOWN)
	check("K12-close-after-page-actions", root.gui_get_focus_owner() == dialog.close_button)
	_tap_key(KEY_LEFT)
	check("K12-page-to-rail", root.gui_get_focus_owner() == players)
	_tap_key(KEY_LEFT)
	check("K12-rail-to-left", root.gui_get_focus_owner() == dialog.network_selector)
	_tap_key(KEY_DOWN)
	check("K11-left-down", root.gui_get_focus_owner() == dialog.way_selector)
	_tap_key(KEY_DOWN)
	check("K12-left-copy", root.gui_get_focus_owner() == dialog._copy)
	_tap_key(KEY_DOWN)
	check("K12-left-help", root.gui_get_focus_owner() == dialog._help)
	_tap_key(KEY_DOWN)
	check("K11-left-wrap", root.gui_get_focus_owner() == dialog.network_selector)
	_tap_key(KEY_TAB, true)
	check("K9-shift-tab-wrap", root.gui_get_focus_owner() == dialog.close_button)
	_tap_key(KEY_TAB)
	check("K9-tab-wrap", root.gui_get_focus_owner() == dialog.network_selector)
	_tap_key(KEY_RIGHT)
	check("K12-left-to-rail", root.gui_get_focus_owner() == players)
	_tap_key(KEY_DOWN)
	await process_frame
	_tap_key(KEY_ENTER)
	check("rail-accept-selects", dialog.selected_page == "textures" and root.gui_get_focus_owner() == textures
		and dialog._notice_scroll.visible and not dialog._notice_stack.visible)
	game.grab_focus()
	dialog.retake_focus()
	check("K16-retake", root.gui_get_focus_owner() == textures)
	game.grab_focus()
	await process_frame
	check("K16-focus-theft", root.gui_get_focus_owner() == textures)
	# Removing the focused rail entry transfers focus to the next surviving control.
	dialog.update("textures", example("textures-unavailable").value)
	check("focus-after-rail-removal", root.gui_get_focus_owner() == mods)
	dialog.update("textures", example("textures-none").value)
	dialog._choose_page("players")
	dialog.way_selector.grab_focus()
	await process_frame
	_tap_key(KEY_ENTER)
	dialog.accept()
	check("K13-duplicate-accept-keeps-list", dialog._list_section == "ways" and root.gui_get_focus_owner() == dialog._list_entries[0])
	var rows := dialog._list_entries
	_tap_key(KEY_TAB, true)
	check("K13-list-wrap", root.gui_get_focus_owner() == rows.back())
	_tap_key(KEY_TAB)
	check("K13-list-only", root.gui_get_focus_owner() == rows[0])
	for index in range(4):
		_tap_pad(JOY_BUTTON_DPAD_DOWN)
	check("K22-disabled-entry-focus", root.gui_get_focus_owner() == rows[3] and dialog._tip_owner == rows[3])
	await process_frame
	var count := sent.size()
	_tap_pad(JOY_BUTTON_A)
	check("K22-disabled-entry-inert", dialog._list_section == "ways" and sent.size() == count)
	_tap_pad(JOY_BUTTON_B)
	check("K7-K17-cancel-list", dialog.visible and dialog._list_section.is_empty() and root.gui_get_focus_owner() == dialog.way_selector)
	var notices: Array = []
	for index in range(12):
		var notice: Dictionary = example("notices-info").value[0]
		notice.id = str(index)
		notices.append(notice)
	dialog.update("notices", notices)
	await process_frame
	await process_frame
	first_action = dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0) as Control
	first_action.grab_focus()
	_tap_key(KEY_PAGEDOWN)
	var scrolled := dialog._notice_scroll.scroll_vertical
	check("K10-page-down", scrolled > 0)
	_tap_pad(JOY_BUTTON_LEFT_SHOULDER)
	check("K10-pad-page-up", dialog._notice_scroll.scroll_vertical < scrolled)
	dialog._help.grab_focus()
	await process_frame
	_tap_key(KEY_ENTER)
	check("help-focus", dialog._help_open and root.gui_get_focus_owner() == dialog._back)
	_tap_key(KEY_ESCAPE)
	check("K7-cancel-subpage", dialog.visible and not dialog._help_open and root.gui_get_focus_owner() == dialog._help)
	dialog._copy.grab_focus()
	dialog._button_part(dialog._copy).set_state(true, false, "Disabled")
	check("focus-successor-on-disable", root.gui_get_focus_owner() == dialog._help)
	dialog._button_part(dialog._copy).set_state(false, false, "Copy")
	dialog.update("code", example("code-off").value)
	dialog._code_action.grab_focus()
	dialog.update("code", example("code-ready").value)
	check("focus-successor-on-rebuild", root.gui_get_focus_owner() == dialog._help)
	dialog.set_pointer(true)
	check("K15-pointer-parking", root.gui_get_focus_owner() == dialog)
	dialog.set_pointer(false)
	check("K15-pad-restores-rail", root.gui_get_focus_owner() == players)
	await process_frame
	await _click(dialog.network_selector.get_global_rect().get_center())
	check("mouse-selector", dialog._list_section == "networks")
	if dialog._list_section.is_empty():
		dialog._open_list("networks")
	await _click(dialog.page.get_global_rect().get_center())
	check("K21-card-closes-only-list", dialog.visible and dialog._list_section.is_empty())
	await process_frame
	await _click(dialog.network_selector.get_global_rect().get_center())
	if dialog._list_section.is_empty():
		dialog._open_list("networks")
	await _click(Vector2(8, 8))
	check("K20-cover-closes-only-list", dialog.visible and dialog._list_section.is_empty())
	await _click(dialog.code_panel.get_global_rect().get_center())
	check("K21-code-click-stays", dialog.visible)
	await _click(Vector2(8, 8))
	check("K19-K20-cover-closes", not dialog.visible and game.presses == 0 and root.gui_get_focus_owner() == game)
	await process_frame
	check("K18-focus-restored-and-freed", not is_instance_valid(dialog) and root.gui_get_focus_owner() == game)
	await _check_releases(parent, game)
	await _check_custom_accept(parent, game)
	await _check_native_accept(parent, game)
	await _check_list_focus_scroll(parent)
	await _check_random_input(parent)
	game.free()


func _check_releases(parent: Control, game: GameInput) -> void:
	var dialog := _new_dialog(parent, {"focus": "way", "own_input": false})
	dialog.set_pointer(true)
	dialog.open()
	check("K14-pointer-open", root.gui_get_focus_owner() == dialog)
	dialog.set_pointer(false)
	check("focus-option-way", root.gui_get_focus_owner() == dialog.way_selector)
	game.dialog = dialog
	_tap_key(KEY_ESCAPE)
	check("own-input-false-escape-passes", dialog.visible and game.seen.back().keycode == KEY_ESCAPE)
	_tap_key(KEY_L)
	check("own-input-false-next", root.gui_get_focus_owner() == dialog._copy)
	_tap_key(KEY_H)
	check("own-input-false-previous", root.gui_get_focus_owner() == dialog.way_selector)
	await process_frame
	_tap_key(KEY_K)
	check("own-input-false-accept", dialog._list_section == "ways")
	_tap_key(KEY_TAB, true)
	check("native-focus-path-list-only", root.gui_get_focus_owner() == dialog._list_entries.back())
	_tap_key(KEY_TAB)
	check("native-focus-path-list-wrap", root.gui_get_focus_owner() == dialog._list_entries[0])
	_tap_key(KEY_J)
	check("own-input-false-cancel-list", dialog._list_section.is_empty() and dialog.visible)
	# One press may reach the dialog through two actions of the game, such as cancel and pause.
	await process_frame
	dialog.accept()
	check("list-open-again", dialog._list_section == "ways")
	root.push_input(_key(KEY_J, true))
	dialog.cancel()
	check("one-press-closes-one-level", dialog._list_section.is_empty() and dialog.visible)
	root.push_input(_key(KEY_J, false))
	dialog.set_pointer(true)
	_tap_key(KEY_L)
	var walked := root.gui_get_focus_owner()
	dialog.retake_focus()
	check("pointer-next-keeps-focus", walked != dialog and root.gui_get_focus_owner() == walked)
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(4, 0)
	root.push_input(motion)
	check("pointer-returns-after-next", root.gui_get_focus_owner() == dialog)
	var sounds: Array[String] = []
	dialog.setup({"play_sound": func(kind: String) -> void: sounds.append(kind)})
	dialog.network_selector.mouse_entered.emit()
	check("sound-hover-pointer", sounds == ["hover"])
	dialog.set_pointer(false)
	sounds.clear()
	dialog.next()
	check("sound-hover-focus", sounds == ["hover"])
	sounds.clear()
	await process_frame
	dialog.accept()
	check("sound-press", sounds.front() == "press")
	dialog.setup({"play_sound": Callable()})
	if not dialog._list_section.is_empty():
		dialog._close_list()
	dialog.set_pointer(true)
	dialog.set_pointer(false)
	root.push_input(_key(KEY_F, true))
	root.push_input(_key(KEY_J, true))
	check("changed-key-hides-immediately", not dialog.visible and not dialog.is_queued_for_deletion())
	var count := game.seen.size()
	root.push_input(_key(KEY_F, false))
	check("unrelated-key-release-passes", game.seen.size() == count + 1 and is_instance_valid(dialog))
	count = game.seen.size()
	root.push_input(_key(KEY_J, true, false, true))
	check("closing-key-repeat-swallowed", game.seen.size() == count and not dialog.is_queued_for_deletion())
	var release := _key(KEY_J, false)
	release.keycode = KEY_Z
	root.push_input(release)
	check("physical-key-release-swallowed", game.seen.size() == count and dialog.is_queued_for_deletion())
	await process_frame
	check("changed-key-freed", not is_instance_valid(dialog))
	dialog = _new_dialog(parent)
	dialog.open()
	dialog.close_button.grab_focus()
	root.push_input(_key(KEY_SPACE, true))
	check("accept-close-waits", not dialog.visible and not dialog.is_queued_for_deletion())
	count = game.seen.size()
	root.push_input(_key(KEY_SPACE, false))
	check("accept-release-swallowed", game.seen.size() == count and dialog.is_queued_for_deletion())
	await process_frame
	dialog = _new_dialog(parent, {"own_input": false})
	dialog.open()
	game.dialog = dialog
	root.push_input(_pad(JOY_BUTTON_B, true, 2))
	check("pad-close-waits", not dialog.visible and not dialog.is_queued_for_deletion())
	count = game.seen.size()
	root.push_input(_pad(JOY_BUTTON_B, false, 3))
	root.push_input(_pad(JOY_BUTTON_A, false, 2))
	check("other-device-and-button-releases-pass", game.seen.size() == count + 2 and not dialog.is_queued_for_deletion())
	count = game.seen.size()
	root.push_input(_pad(JOY_BUTTON_B, false, 2))
	check("exact-pad-release-swallowed", game.seen.size() == count and dialog.is_queued_for_deletion())
	await process_frame
	for index in range(10):
		dialog = _new_dialog(parent)
		dialog.open()
		root.push_input(_pad(JOY_BUTTON_START, true))
		check("K7-start-close-waits-%d" % index, not dialog.visible and not dialog.is_queued_for_deletion())
		var newer := _new_dialog(parent)
		newer.open()
		count = game.seen.size()
		root.push_input(_pad(JOY_BUTTON_START, false))
		check("reopen-during-release-%d" % index, dialog.is_queued_for_deletion() and newer.visible
			and newer.is_ancestor_of(root.gui_get_focus_owner()) and game.seen.size() == count)
		newer.close()
		await process_frame
		check("reopen-freed-%d" % index, not is_instance_valid(dialog) and not is_instance_valid(newer))
	dialog = _new_dialog(parent)
	dialog.open()
	root.push_input(_key(KEY_ESCAPE, true))
	check("K7-escape-hides", not dialog.visible and not dialog.is_queued_for_deletion())
	root.focus_exited.emit()
	await process_frame
	check("window-focus-loss-frees", not is_instance_valid(dialog))
	# More than one invisible instance can be waiting for different releases.
	dialog = _new_dialog(parent)
	dialog.open()
	root.push_input(_pad(JOY_BUTTON_B, true, 2))
	var another := _new_dialog(parent)
	another.open()
	root.push_input(_pad(JOY_BUTTON_B, true, 3))
	count = game.seen.size()
	root.push_input(_pad(JOY_BUTTON_B, false, 2))
	check("two-waiters-first-release", dialog.is_queued_for_deletion() and not another.is_queued_for_deletion()
		and game.seen.size() == count)
	root.push_input(_pad(JOY_BUTTON_B, false, 3))
	check("two-waiters-second-release", another.is_queued_for_deletion() and game.seen.size() == count)
	await process_frame
	var holder := Control.new()
	holder.size = parent.size
	parent.add_child(holder)
	dialog = _new_dialog(holder)
	dialog.open()
	root.push_input(_key(KEY_ESCAPE, true))
	holder.free()
	check("parent-freed-during-wait", not is_instance_valid(dialog))


# A kit may supply a plain Control with its own press signal and disable behaviour.
class KitControl extends Control:
	signal triggered

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
			triggered.emit()

	func set_state(state: Dictionary) -> void:
		if state.disabled or state.busy:
			release_focus()
			focus_mode = Control.FOCUS_NONE
		else:
			focus_mode = Control.FOCUS_ALL


func _check_custom_accept(parent: Control, game: GameInput) -> void:
	var factory := func(_role: String, _caption: String) -> Dictionary:
		var control := KitControl.new()
		return {"control": control, "on_pressed": func(handler: Callable) -> void: control.triggered.connect(handler),
			"set_state": control.set_state}
	var dialog := _new_dialog(parent, {"own_input": false, "make_button": factory})
	dialog.update("code", example("code-off").value)
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.open()
	game.dialog = dialog
	dialog._code_action.grab_focus()
	var control := dialog._code_action as KitControl
	_tap_key(KEY_K)
	control.triggered.emit()
	check("K23-custom-accept-once", sent == ["opened", "code_action"])
	dialog._button_part(control).set_state(false, true, "Busy")
	check("custom-disable-keeps-focus", root.gui_get_focus_owner() == dialog._help)
	control.triggered.emit()
	check("custom-busy-inert", sent == ["opened", "code_action"])
	dialog._button_part(control).set_state(false, false, "Ready")
	await process_frame
	await _click(control.get_global_rect().get_center())
	check("custom-mouse-accept", sent == ["opened", "code_action", "code_action"])
	# With an open list the engine logs an error if a plain Control is looked up in it; the runner refuses any.
	dialog.update("players", example("players-problem").value)
	dialog._open_list("networks")
	await process_frame
	check("custom-page-order", not dialog._list_entries.is_empty() and dialog._page_order().any(
		func(entry: Control) -> bool: return entry is KitControl and dialog.page_body.is_ancestor_of(entry)))
	dialog.cancel()
	await process_frame
	dialog.close_button.grab_focus()
	await process_frame
	root.push_input(_key(KEY_K, true))
	check("custom-accept-close-waits", not dialog.visible and not dialog.is_queued_for_deletion())
	var count := game.seen.size()
	root.push_input(_key(KEY_K, false))
	check("custom-accept-release", game.seen.size() == count and dialog.is_queued_for_deletion())
	await process_frame


func _check_native_accept(parent: Control, game: GameInput) -> void:
	var dialog := _new_dialog(parent, {"own_input": false})
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.open()
	game.dialog = dialog
	dialog._copy.grab_focus()
	root.push_input(_key(KEY_SPACE, true))
	await process_frame
	root.push_input(_key(KEY_SPACE, false))
	check("K23-native-and-game-accept-once-across-frames", sent == ["opened", "copy"])
	dialog.close()
	await process_frame


func _check_list_focus_scroll(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	var many: Dictionary = example("networks-list").value
	for index in range(20):
		var entry: Dictionary = many.entries[1].duplicate(true)
		entry.id = "network%d" % index
		many.entries.append(entry)
	many.chosen = many.entries.back().id
	dialog.update("networks", many)
	dialog.open()
	dialog.network_selector.grab_focus()
	_tap_key(KEY_ENTER)
	await process_frame
	await process_frame
	var last: Control = dialog._list_entries.back()
	check("open-long-list-focus-visible", root.gui_get_focus_owner() == last
		and dialog._dropdown_scroll.get_global_rect().has_point(last.get_global_rect().get_center()))
	var scroll_position := dialog._dropdown_scroll.scroll_vertical
	_tap_key(KEY_PAGEUP)
	check("K10-list-page-up", dialog._dropdown_scroll.scroll_vertical < scroll_position)
	_tap_pad(JOY_BUTTON_RIGHT_SHOULDER)
	check("K10-list-shoulder-down", dialog._dropdown_scroll.scroll_vertical >= scroll_position)
	dialog.close()
	await process_frame


func _check_random_input(parent: Control) -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 7301
	var keys: Array[Key] = [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_TAB, KEY_SPACE, KEY_ESCAPE, KEY_PAGEDOWN]
	var pads: Array[JoyButton] = [JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN, JOY_BUTTON_DPAD_LEFT,
		JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_A, JOY_BUTTON_B, JOY_BUTTON_RIGHT_SHOULDER]
	var updates := ["code-ready", "code-off", "ways-ready", "ways-problem", "textures-none", "textures-unavailable", "notices-info", "notices-empty"]
	var dialog := _new_dialog(parent)
	dialog.open()
	var ok := true
	for index in range(200):
		if random.randi_range(0, 2) == 0:
			var fixture := example(updates[random.randi_range(0, updates.size() - 1)])
			dialog.update(fixture.section, fixture.value)
		if random.randi_range(0, 1) == 0:
			_tap_key(keys[random.randi_range(0, keys.size() - 1)], false)
		else:
			_tap_pad(pads[random.randi_range(0, pads.size() - 1)])
		if not dialog.visible:
			await process_frame
			dialog = _new_dialog(parent)
			dialog.open()
		await process_frame
		var owner := root.gui_get_focus_owner()
		ok = ok and is_instance_valid(owner) and dialog.is_ancestor_of(owner) and owner in dialog._focus_order()
		ok = ok and dialog.page.visible and dialog.selected_page in dialog._rail_entries
		if not dialog._list_section.is_empty():
			ok = ok and dialog._dropdown.is_ancestor_of(owner)
		if not ok:
			print("Random input first failure at event ", index, " focus=", owner, " page=", dialog.selected_page)
			break
	check("200-random-events-with-updates", ok)
	dialog.close()
	await process_frame


func _place_button(caption: String) -> Control:
	var button := Button.new()
	button.text = caption
	return button


func _check_places(parent: Control) -> void:
	var dialog: Variant = _new_dialog(parent)
	# The example is also a regression test on earlier versions of the frame.
	var places: Variant = dialog.get("places")
	check("places-present", places != null)
	if places == null:
		dialog.free()
		return
	var network := {"kind": "other", "title": "Extra network", "line": "gamebox.local"}
	var way := {"title": "Extra way", "icon": "link", "state": "ready", "line": "Available", "enabled": true}
	places.add_page("extra", 150, {"title": "Extra page", "icon": "net", "value": "2", "warn": true},
		_place_button.bind("Extra page content"))
	places.add_card("hint", 30, "extra", _place_button.bind("Extra hint"))
	places.add_row("row", 20, "extra", _place_button.bind("Extra row"))
	places.add_player_row("player_row", 10, "marta", _place_button.bind("Extra player action"))
	places.add_way("extra_way", -1, way)
	places.add_network("extra_network", -1, network)
	places.add_network("extra_internet", -2, {"kind": "internet", "title": "Extra internet"})
	# Registering takes a snapshot of the supplied values.
	network.title = "Caller mutation"
	way.title = "Caller mutation"
	var received: Array[Dictionary] = []
	dialog.command.connect(func(command: String, args: Dictionary) -> void:
		received.append({"command": command, "args": args}))
	dialog.update("players", example("players-playing").value)
	dialog.update("notices", example("notices-info").value)
	dialog.open()
	await process_frame
	check("places-page-order", dialog.pages.map(func(info: Dictionary) -> String: return info.id)
		== ["extra", "players", "textures", "mods"])
	check("places-rail-info", dialog.pages[0] == {"id": "extra", "title": "Extra page", "icon": "net",
		"value": "2", "warn": true} and dialog.heading.text == "Extra page")
	var page := dialog._place_pages.extra as VBoxContainer
	check("places-card-row-order", page.get_child(0).name == "extra"
		and page.get_child(1).name == "row" and page.get_child(2).name == "hint")
	check("places-first-page-notices-above", dialog._notice_stack.is_visible_in_tree()
		and dialog._notice_stack.get_index() < page.get_index()
		and dialog._notice_stack.get_global_rect().end.y <= page.get_global_rect().position.y)
	var row := page.get_node("row") as Button
	var activated: Array[bool] = []
	row.pressed.connect(func() -> void: activated.append(true))
	dialog._focus_target(row)
	dialog.accept()
	check("places-focus-and-accept", row.has_focus() and activated.size() == 1)
	dialog.update("textures", example("textures-running").value)
	parent.size = Vector2(1680, 1260)
	await process_frame
	check("places-state-preserved", dialog.selected_page == "extra" and page.get_node("row") == row
		and row.has_focus() and _unscaled(page))
	dialog._choose_page("players")
	var player_row := dialog._place_pages.players.get_node("player_row/player_row") as Button
	check("places-player-row-visible", player_row.is_visible_in_tree() and not page.is_visible_in_tree()
		and not dialog._notice_stack.is_visible_in_tree())
	dialog._focus_target(player_row)
	dialog.update("players", example("players-empty").value)
	await process_frame
	check("places-player-absent-focus-kept", not player_row.is_visible_in_tree()
		and dialog.is_ancestor_of(root.gui_get_focus_owner()))
	dialog.update("players", example("players-playing").value)
	check("places-player-returns", player_row.is_visible_in_tree())
	dialog._show_help()
	check("places-help-hides-content", not player_row.is_visible_in_tree())
	dialog.cancel()
	check("places-cancel-restores-content", player_row.is_visible_in_tree())
	dialog._open_list("networks")
	check("places-network-order-and-filter", dialog._list_entries[0].get_meta("entry").id == "extra_network"
		and dialog._list_entries[0].get_node("Title").text == "Extra network"
		and dialog._list_entries.size() == 7)
	dialog._list_entries[0].pressed.emit()
	check("places-network-command", received.back() == {"command": "choose_network", "args": {"id": "extra_network"}})
	var updated: Dictionary = example("networks-list").value
	updated.chosen = "extra_network"
	updated.entries.append({"id": "extra_network", "kind": "other", "title": "Updated extra network", "line": "Updated"})
	dialog.update("networks", updated)
	check("places-network-updated", dialog.network_selector.get_node("Title").text == "Updated extra network")
	dialog._open_list("networks")
	check("places-network-no-duplicate", dialog._list_entries.size() == 7 and dialog._list_entries[0].has_node("Chosen"))
	dialog.cancel()
	dialog._open_list("ways")
	await process_frame
	check("places-way-order", dialog._list_entries[0].get_meta("entry").id == "extra_way"
		and dialog._list_entries[0].get_node("Title").text == "Extra way")
	dialog._list_entries[0].pressed.emit()
	check("places-way-command", received.back() == {"command": "choose_way", "args": {"id": "extra_way"}})
	var ways: Dictionary = example("ways-ready").value
	ways.chosen = "extra_way"
	dialog.update("ways", ways)
	check("places-way-chosen", dialog.way_selector.get_node("Title").text == "Extra way")
	dialog.close()
	await process_frame
	check("places-owned-controls-freed", not is_instance_valid(row) and not is_instance_valid(player_row))
	var other: Variant = _new_dialog(parent)
	other.open()
	check("places-per-instance", other.pages.size() == 3 and other._join_data("ways").entries.size() == 5)
	other.close()
	await process_frame
	var long_rail: Variant = _new_dialog(parent)
	for index in 8:
		long_rail.places.add_page("page%d" % index, 500 + index,
			{"title": "Page %d" % index, "icon": "net", "value": "", "warn": false})
	long_rail.open()
	await process_frame
	long_rail._choose_page("page7")
	var last := long_rail._rail_entries["page7"] as Button
	long_rail._focus_target(last)
	await process_frame
	await process_frame
	check("places-overflow-rail-scrolls", long_rail._rail_scroll.scroll_vertical > 0
		and long_rail._rail_scroll.get_global_rect().has_point(last.get_global_rect().get_center())
		and last.has_focus())
	long_rail.close()
	await process_frame


func _check_dialog_interactions(parent: Control) -> void:
	parent.size = Vector2(1920, 1080)
	for own_input in [true, false]:
		await _check_held_clicks(parent, own_input)
	await _check_press_mode_close(parent)
	await _check_axis_navigation(parent)
	await _check_scroll_without_actions(parent)
	await _check_tip_and_resize(parent)
	for own_input in [true, false]:
		await _check_registered_buttons(parent, own_input)


func _check_held_clicks(parent: Control, own_input: bool) -> void:
	var dialog := _new_dialog(parent, {"own_input": own_input})
	var prefix := "mouse-%s-" % own_input
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.update("ways", example("ways-setup").value)
	dialog.update("notices", example("notices-warn").value)
	dialog.set_pointer(true)
	dialog.open()
	await process_frame
	await _click(dialog.network_selector.get_global_rect().get_center(), func() -> void:
		dialog.update("textures", example("textures-running").value)
		dialog.retake_focus())
	await process_frame
	check(prefix + "selector", dialog._list_section == "networks" and root.gui_get_focus_owner() == dialog)
	if dialog._list_section.is_empty():
		dialog._open_list("networks")
	await process_frame
	await _click(dialog._list_entries[0].get_global_rect().get_center())
	await process_frame
	check(prefix + "row", dialog._list_section.is_empty() and sent.count("choose_network") == 1
		and root.gui_get_focus_owner() == dialog)
	dialog._close_list()
	dialog._open_list("ways")
	await process_frame
	var setup := dialog._list_entries[2].get_node("Setup") as Control
	await _click(setup.get_global_rect().get_center())
	await process_frame
	check(prefix + "setup", dialog._list_section.is_empty() and sent.count("setup_way") == 1
		and root.gui_get_focus_owner() == dialog)
	dialog._close_list()
	var action := dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0) as Control
	await _click(action.get_global_rect().get_center())
	await process_frame
	check(prefix + "notice", sent.count("notice_action") == 1 and root.gui_get_focus_owner() == dialog)
	await _click((dialog.rail.get_node("textures") as Control).get_global_rect().get_center())
	await process_frame
	check(prefix + "rail", dialog.selected_page == "textures" and root.gui_get_focus_owner() == dialog)
	await _click(dialog.close_button.get_global_rect().get_center())
	check(prefix + "close", not dialog.visible and sent.count("closed") == 1)
	if dialog.visible:
		dialog.close()
	await process_frame


func _check_press_mode_close(parent: Control) -> void:
	var game := GameInput.new()
	game.size = parent.size
	parent.add_child(game)
	game.grab_focus()
	var factory := func(_role: String, caption: String) -> Button:
		var button := Button.new()
		button.text = caption
		button.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
		return button
	var dialog := _new_dialog(parent, {"own_input": false, "make_button": factory})
	dialog.open()
	game.dialog = dialog
	dialog.close_button.grab_focus()
	root.push_input(_key(KEY_SPACE, true))
	await process_frame
	var waiting := is_instance_valid(dialog) and not dialog.visible
	var count := game.seen.size()
	root.push_input(_key(KEY_SPACE, false))
	check("native-press-close-waits-and-swallows", waiting and game.seen.size() == count)
	await process_frame
	check("native-press-close-freed", not is_instance_valid(dialog))
	var binding := _pad(JOY_BUTTON_A, true, 2)
	InputMap.action_add_event("ui_accept", binding)
	dialog = _new_dialog(parent, {"own_input": false, "make_button": factory})
	dialog.open()
	game.dialog = dialog
	dialog.close_button.grab_focus()
	root.push_input(_pad(JOY_BUTTON_A, true, 2))
	await process_frame
	waiting = is_instance_valid(dialog) and not dialog.visible
	count = game.seen.size()
	root.push_input(_pad(JOY_BUTTON_A, false, 3))
	root.push_input(_pad(JOY_BUTTON_A, false, 2))
	check("native-pad-press-close-exact-release", waiting and game.seen.size() == count + 1)
	await process_frame
	check("native-pad-press-close-freed", not is_instance_valid(dialog))
	InputMap.action_erase_event("ui_accept", binding)
	dialog = _new_dialog(parent, {"own_input": false, "make_button": factory})
	dialog.open()
	game.dialog = dialog
	root.push_input(_key(KEY_F, true))
	dialog.set_pointer(true)
	await _click(dialog.close_button.get_global_rect().get_center())
	await process_frame
	check("mouse-close-unrelated-key-no-wait", not is_instance_valid(dialog))
	if is_instance_valid(dialog):
		dialog.close()
	count = game.seen.size()
	root.push_input(_key(KEY_F, false))
	check("mouse-close-unrelated-release-passes", game.seen.size() == count + 1)
	await process_frame
	game.free()


func _axis(value: float, device: int = 0) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = JOY_AXIS_LEFT_Y
	event.axis_value = value
	event.device = device
	root.push_input(event)


func _check_axis_navigation(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	dialog.open()
	var players := dialog.rail.get_node("players") as Control
	var textures := dialog.rail.get_node("textures") as Control
	var mods := dialog.rail.get_node("mods") as Control
	for value in [0.3, 0.6, 0.75, 0.9, 1.0, 0.8, 0.55, 0.2, 0.0]:
		_axis(value)
	check("one-tilt", textures.has_focus())
	textures.grab_focus()
	_axis(0.9)
	_axis(1.0)
	check("second-tilt", mods.has_focus())
	mods.grab_focus()
	_axis(-1.0)
	_axis(-0.8)
	check("direct-axis-reversal", textures.has_focus())
	textures.grab_focus()
	# The built-in mapping uses device zero on some engine versions.
	var binding := InputEventJoypadMotion.new()
	binding.device = 1
	binding.axis = JOY_AXIS_LEFT_Y
	binding.axis_value = -1.0
	InputMap.action_add_event("ui_up", binding)
	_axis(-1.0, 1)
	_axis(-0.8, 1)
	check("independent-axis-device", players.has_focus())
	_axis(0.0)
	_axis(0.0, 1)
	InputMap.action_erase_event("ui_up", binding)
	players.grab_focus()
	root.push_input(_key(KEY_DOWN, true))
	root.push_input(_key(KEY_DOWN, true, false, true))
	root.push_input(_key(KEY_DOWN, false))
	check("key-repeat", mods.has_focus())
	players.grab_focus()
	var axis_binding := InputEventJoypadMotion.new()
	axis_binding.axis = JOY_AXIS_RIGHT_X
	axis_binding.axis_value = 1.0
	InputMap.action_add_event("ui_focus_next", axis_binding)
	root.push_input(axis_binding)
	var held := axis_binding.duplicate() as InputEventJoypadMotion
	held.axis_value = 0.8
	root.push_input(held)
	check("other-axis-binding-once", textures.has_focus() and root.is_input_handled())
	held.axis_value = 0
	root.push_input(held)
	InputMap.action_erase_event("ui_focus_next", axis_binding)
	dialog.close()
	await process_frame


func _check_scroll_without_actions(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	dialog.update("textures", example("textures-ready").value)
	var notices: Array = []
	for index in 10:
		var notice: Dictionary = example("notices-warn").value[0]
		notice.id = str(index)
		notice.actions = []
		notices.append(notice)
	dialog.update("notices", notices)
	dialog.open()
	await process_frame
	await process_frame
	_tap_key(KEY_RIGHT)
	check("notices-no-actions-page-focus", dialog.close_button.has_focus())
	_tap_key(KEY_PAGEDOWN)
	var scrolled := dialog._notice_scroll.scroll_vertical
	check("notices-no-actions-page-down", scrolled > 0)
	_tap_key(KEY_PAGEUP)
	check("notices-no-actions-page-up", scrolled > 0 and dialog._notice_scroll.scroll_vertical == 0)
	_tap_pad(JOY_BUTTON_RIGHT_SHOULDER)
	check("notices-no-actions-shoulder-down", dialog._notice_scroll.scroll_vertical > 0)
	var bar := dialog._notice_scroll.get_v_scroll_bar()
	bar.value = (bar.max_value - bar.page) * 0.4
	await process_frame
	var fraction := bar.value / (bar.max_value - bar.page)
	parent.size = Vector2(1280, 800)
	for frame in 4:
		await process_frame
	check("resize-unfocused-page-relative-scroll", absf(bar.value - fraction * (bar.max_value - bar.page)) <= 1
		and dialog.close_button.has_focus())
	parent.size = Vector2(1920, 1080)
	for frame in 4:
		await process_frame
	dialog.close()
	await process_frame


func _check_tip_and_resize(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	var many: Dictionary = example("networks-list").value
	for index in 6:
		var entry: Dictionary = many.entries[0].duplicate(true)
		entry.id = "extra%d" % index
		many.entries.insert(0, entry)
	many.chosen = "name"
	dialog.update("networks", many)
	dialog.open()
	dialog.network_selector.grab_focus()
	_tap_key(KEY_ENTER)
	for frame in 4:
		await process_frame
	var row: Control = dialog._list_entries.back()
	var title := row.get_node("Title") as Control
	check("tip-avoids-title", is_instance_valid(dialog._tip) and dialog._tip.visible
		and not dialog._tip.get_global_rect().intersects(title.get_global_rect()))
	_tap_key(KEY_PAGEUP)
	for frame in 3:
		await process_frame
	check("tip-hidden-offscreen", not is_instance_valid(dialog._tip) or not dialog._tip.is_visible_in_tree())
	_tap_key(KEY_PAGEDOWN)
	for frame in 3:
		await process_frame
	check("tip-returns-with-row", is_instance_valid(dialog._tip) and dialog._tip.is_visible_in_tree()
		and not dialog._tip.get_global_rect().intersects(title.get_global_rect()))
	for dimensions in [Vector2(1280, 800), Vector2(1920, 1080)]:
		parent.size = dimensions
		for frame in 4:
			await process_frame
		check("list-resize-visible-%s" % dimensions, row.has_focus()
			and dialog._dropdown_scroll.get_global_rect().grow(1.0).encloses(row.get_global_rect()))
	dialog.close()
	await process_frame
	dialog = _new_dialog(parent)
	for index in 12:
		dialog.places.add_row("tall%d" % index, index, "players", _tall_button)
	dialog.open()
	await process_frame
	row = dialog._place_pages.players.get_node("tall11") as Control
	row.grab_focus()
	for frame in 4:
		await process_frame
	for dimensions in [Vector2(1280, 800), Vector2(1920, 1080)]:
		parent.size = dimensions
		for frame in 4:
			await process_frame
		check("page-resize-visible-%s" % dimensions, row.has_focus()
			and dialog._notice_scroll.get_global_rect().grow(1.0).encloses(row.get_global_rect()))
	dialog.close()
	await process_frame


func _tall_button() -> Control:
	var button := Button.new()
	button.custom_minimum_size.y = 140
	return button


class ForwardingGame extends GameInput:
	func _input(event: InputEvent) -> void:
		super._input(event)
		if is_instance_valid(dialog) and dialog.visible and event is InputEventKey \
				and event.keycode == KEY_SPACE and event.pressed:
			dialog.accept()


func _check_registered_buttons(parent: Control, own_input: bool) -> void:
	var game := ForwardingGame.new()
	game.size = parent.size
	parent.add_child(game)
	var dialog := _new_dialog(parent, {"own_input": own_input})
	var prefix := "registered-%s-" % own_input
	game.dialog = dialog
	var checkbox := CheckBox.new()
	var group := ButtonGroup.new()
	var first := CheckBox.new()
	var second := CheckBox.new()
	first.button_group = group
	second.button_group = group
	first.button_pressed = true
	var disabled := Button.new()
	dialog.places.add_row("checkbox", 0, "players", func() -> Control: return checkbox)
	dialog.places.add_row("first", 1, "players", func() -> Control: return first)
	dialog.places.add_row("second", 2, "players", func() -> Control: return second)
	dialog.places.add_row("disabled", 3, "players", func() -> Control: return disabled)
	var toggled: Array[bool] = []
	var pressed: Array[bool] = []
	checkbox.toggled.connect(func(value: bool) -> void: toggled.append(value))
	checkbox.pressed.connect(func() -> void: pressed.append(true))
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.open()
	checkbox.grab_focus()
	await process_frame
	_tap_key(KEY_ENTER if own_input else KEY_SPACE)
	check(prefix + "toggle-on", checkbox.button_pressed and toggled == [true] and pressed.size() == 1)
	await process_frame
	if own_input:
		_tap_pad(JOY_BUTTON_A)
	else:
		_tap_key(KEY_SPACE)
	check(prefix + "toggle-off", not checkbox.button_pressed and toggled == [true, false] and pressed.size() == 2)
	first.grab_focus()
	await process_frame
	dialog.accept()
	check(prefix + "group-keeps-selected", first.button_pressed and not second.button_pressed)
	second.grab_focus()
	await process_frame
	dialog.accept()
	check(prefix + "group-switch", second.button_pressed and not first.button_pressed)
	disabled.grab_focus()
	await process_frame
	disabled.disabled = true
	await process_frame
	await process_frame
	_tap_key(KEY_SPACE)
	check(prefix + "disabled-first-press-repairs-only", dialog.visible and sent == ["opened"]
		and dialog.close_button.has_focus())
	if dialog.visible:
		await process_frame
		_tap_key(KEY_SPACE)
		check(prefix + "second-press-activates", not dialog.visible and sent == ["opened", "closed"])
	else:
		check(prefix + "second-press-activates", false)
	await process_frame
	game.free()


func _check_live_updates(parent: Control) -> void:
	await _check_invalid_collections(parent)
	await _check_help_steps(parent)
	await _check_binding_close(parent)
	await _check_binding_accept(parent)
	await _check_scaled_code(parent)
	await _check_registered_network_override(parent)
	await _check_notice_focus_update(parent)
	for supplied in [false, true]:
		for pointer in [false, true]:
			await _check_live_tip(parent, supplied, pointer)


func _check_invalid_collections(parent: Control) -> void:
	for bad in [{}, "x", 17, null]:
		for section in ["networks", "players", "notices"]:
			var fixture: Dictionary = example({"networks": "networks-list", "players": "players-playing",
				"notices": "notices-warn"}[section])
			var good: Variant = fixture.value
			var invalid: Variant = good.duplicate(true)
			match section:
				"networks": invalid.entries = bad
				"players": invalid.people[0].devices = bad
				"notices": invalid = bad
			var dialog := _new_dialog(parent, {"internet": true})
			dialog.update(section, good)
			dialog.open()
			dialog.update(section, invalid)
			check("reject-collection-%s-%s" % [section, typeof(bad)], dialog.sections.values[section] == good)
			dialog.close()
			await process_frame


func _check_help_steps(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	var valid := [{"title": "a", "text": "b"}]
	dialog.setup({"help": valid})
	for invalid in [["x"], [{"title": 1}], [{"text": []}]]:
		dialog.setup({"help": invalid})
		check("reject-help-step-%s" % str(invalid), dialog.options.help == valid)
	dialog.setup({"help": [{"title": "a", "text": "b", "future": "ignored"}]})
	check("help-ignores-unknown-fields", dialog.options.help == valid)
	dialog.free()


class BindingControl extends KitControl:
	var press_mode := false
	var armed: Dictionary = {}

	func _gui_input(event: InputEvent) -> void:
		var id := ""
		if event is InputEventKey and event.keycode == KEY_K:
			id = "key"
		elif event is InputEventJoypadButton and event.button_index == JOY_BUTTON_X:
			id = "pad:%d" % event.device
		else:
			super._gui_input(event)
			return
		if event.pressed:
			if press_mode:
				triggered.emit()
				accept_event()
			else:
				armed[id] = true
		elif armed.has(id):
			armed.erase(id)
			triggered.emit()


class BindingGame extends GameInput:
	func _unhandled_input(event: InputEvent) -> void:
		if is_instance_valid(dialog) and dialog.visible and event is InputEventJoypadButton \
				and event.button_index == JOY_BUTTON_X and event.pressed:
			dialog.accept()
			get_viewport().set_input_as_handled()
		else:
			super._unhandled_input(event)


func _binding_factory(press_mode: bool) -> Callable:
	return func(_role: String, _caption: String) -> Dictionary:
		var control := BindingControl.new()
		control.press_mode = press_mode
		return {"control": control, "on_pressed": func(handler: Callable) -> void: control.triggered.connect(handler),
			"set_state": control.set_state}


func _binding_input(pad: bool, pressed: bool, device: int = 1) -> InputEvent:
	return _pad(JOY_BUTTON_X, pressed, device) if pad else _key(KEY_K, pressed)


func _check_binding_close(parent: Control) -> void:
	var game := BindingGame.new()
	game.size = parent.size
	parent.add_child(game)
	for own_input in [false, true]:
		for pad in [false, true]:
			game.grab_focus()
			var dialog := _new_dialog(parent, {"own_input": own_input, "make_button": _binding_factory(true)})
			dialog.open()
			game.dialog = dialog
			dialog.close_button.grab_focus()
			root.push_input(_binding_input(pad, true))
			await process_frame
			await process_frame
			var waiting := is_instance_valid(dialog) and not dialog.visible
			var count := game.seen.size()
			root.push_input(_binding_input(pad, false))
			check("kit-press-close-exact-release-%s-%s" % [own_input, pad], waiting and game.seen.size() == count)
			await process_frame
			check("kit-press-close-frees-%s-%s" % [own_input, pad], not is_instance_valid(dialog))
			if is_instance_valid(dialog):
				dialog.free()
	game.free()


func _check_binding_accept(parent: Control) -> void:
	var game := BindingGame.new()
	game.size = parent.size
	parent.add_child(game)
	var dialog := _new_dialog(parent, {"own_input": false, "make_button": _binding_factory(false)})
	dialog.update("notices", example("notices-info").value)
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.open()
	game.dialog = dialog
	await process_frame
	for name in ["copy", "notice_action", "code_action"]:
		if name == "code_action":
			dialog.update("code", example("code-off").value)
			await process_frame
		var target: Control = dialog._copy
		if name == "notice_action":
			target = dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0)
		elif name == "code_action":
			target = dialog._code_action
		for pad in [false, true]:
			target.grab_focus()
			var count := sent.count(name)
			for attempt in 2:
				root.push_input(_binding_input(pad, true))
				await process_frame
				await process_frame
				root.push_input(_binding_input(pad, false))
				check("kit-release-once-%s-%s-%d" % [name, pad, attempt], sent.count(name) == count + attempt + 1)
			await process_frame
		target.grab_focus()
		var count := sent.count(name)
		root.push_input(_key(KEY_K, true))
		await process_frame
		await _click(target.get_global_rect().get_center())
		await process_frame
		root.push_input(_key(KEY_K, false))
		check("kit-mouse-during-held-key-%s" % name, sent.count(name) == count + 2)
		await process_frame
		count = sent.count(name)
		root.push_input(_binding_input(true, true, 1))
		await process_frame
		root.push_input(_binding_input(true, true, 2))
		await process_frame
		root.push_input(_binding_input(true, false, 1))
		root.push_input(_binding_input(true, false, 2))
		check("kit-independent-pad-devices-%s" % name, sent.count(name) == count + 2)
		await process_frame
	dialog.close()
	await process_frame
	game.free()


func _check_scaled_code(parent: Control) -> void:
	var old_size := root.size
	var old_mode := root.content_scale_mode
	var old_aspect := root.content_scale_aspect
	var old_content := root.content_scale_size
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	for dimensions in [[Vector2i(1920, 1080), Vector2i(1280, 720)],
			[Vector2i(1920, 1080), Vector2i(2560, 1440)],
			[Vector2i(1728, 1080), Vector2i(1280, 800)],
			[Vector2i(1920, 1080), Vector2i(1920, 1080)]]:
		root.content_scale_size = dimensions[0]
		root.size = dimensions[1]
		parent.size = Vector2(dimensions[0])
		await process_frame
		var dialog := _new_dialog(parent)
		dialog.open()
		await process_frame
		await process_frame
		_check_screen_modules(dialog, "%s-%s" % [dimensions[0], dimensions[1]])
		if dimensions[1] == Vector2i(1920, 1080):
			root.size = Vector2i(1366, 900)
			for frame in 4:
				await process_frame
			_check_screen_modules(dialog, "window-only-resize")
		dialog.close()
		await process_frame
	root.content_scale_mode = old_mode
	root.content_scale_aspect = old_aspect
	root.content_scale_size = old_content
	root.size = old_size
	parent.size = Vector2(1920, 1080)
	await process_frame


func _check_screen_modules(dialog: Dialog, label: String) -> void:
	var panel_transform := root.get_final_transform() * dialog.code_panel.get_global_transform_with_canvas()
	var qr_transform := root.get_final_transform() * dialog._qr.get_global_transform_with_canvas()
	var panel_rect := panel_transform * Rect2(Vector2.ZERO, dialog.code_panel.size)
	var qr_rect := qr_transform * Rect2(Vector2.ZERO, dialog._qr.size)
	var modules := dialog._qr.texture.get_width()
	var pixels := qr_rect.size / modules
	var inner := panel_rect.end.floor() - panel_rect.position.ceil()
	var maximum := floorf(minf(inner.x, inner.y) / modules)
	print("SCREEN QR ", label, " pixels ", pixels, " origin ", qr_rect.position, " max ", maximum)
	check("screen-qr-whole-maximal-" + label, pixels.distance_to(Vector2(maximum, maximum)) < 0.01
		and qr_rect.position.distance_to(qr_rect.position.round()) < 0.01
		and panel_rect.grow(0.01).encloses(qr_rect) and dialog._qr.scale == Vector2.ONE)


func _check_registered_network_override(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	dialog.places.add_network("extra", 0, {"kind": "ethernet", "title": "My LAN", "line": "local"})
	var value := {"chosen": "extra", "entries": [{"id": "extra", "kind": "internet", "title": "Remote", "line": "remote"}]}
	dialog.update("networks", value)
	dialog.open()
	check("registered-network-internet-override-filtered", dialog._join_data("networks").entries.is_empty()
		and dialog.network_selector.get_node("Title").text == dialog.text("network.empty"))
	dialog.setup({"internet": true})
	check("registered-network-internet-override-enabled", dialog._chosen("networks").get("title") == "Remote")
	dialog.setup({"internet": false})
	value.entries[0].kind = "ethernet"
	value.entries[0].title = "Current LAN"
	dialog.update("networks", value)
	check("registered-network-current-lan", dialog._chosen("networks").get("title") == "Current LAN")
	value.entries = []
	dialog.update("networks", value)
	check("registered-network-fallback-when-absent", dialog._chosen("networks").get("title") == "My LAN")
	value.entries = [{"id": "extra", "kind": "internet", "title": "Remote"},
		{"id": "other", "kind": "wifi", "title": "Other"}]
	dialog.update("networks", value)
	dialog._open_list("networks")
	value.entries[0].title = "Changed remote"
	dialog.update("networks", value)
	check("filtered-network-change-refreshes-list", dialog._list_section.is_empty()
		and dialog._join_data("networks").entries.size() == 1)
	dialog.close()
	await process_frame


func _check_notice_focus_update(parent: Control) -> void:
	var dialog := _new_dialog(parent)
	dialog.update("textures", example("textures-ready").value)
	dialog.places.add_row("row", 0, "players", _place_button.bind("Registered"))
	dialog.open()
	await process_frame
	var row := dialog._place_pages.players.get_node("row") as Button
	var pressed: Array[bool] = []
	row.pressed.connect(func() -> void: pressed.append(true))
	_tap_key(KEY_RIGHT)
	var notices: Array = []
	for index in 6:
		var notice: Dictionary = example("notices-info").value[0]
		notice.id = str(index)
		notices.append(notice)
	dialog.update("notices", notices)
	for frame in 6:
		await process_frame
	check("notice-update-reveals-focused-row", row.has_focus()
		and dialog._notice_scroll.get_global_rect().grow(1).encloses(row.get_global_rect()))
	_tap_key(KEY_ENTER)
	check("notice-update-visible-row-accepts", pressed.size() == 1)
	_tap_key(KEY_PAGEUP)
	await process_frame
	var old_offset := dialog._notice_scroll.scroll_vertical
	notices[0].id = "changed"
	dialog.update("notices", notices)
	for frame in 4:
		await process_frame
	check("notice-update-preserves-deliberate-scroll", row.has_focus() and dialog._notice_scroll.scroll_vertical == old_offset
		and not dialog._notice_scroll.get_global_rect().intersects(row.get_global_rect()))
	dialog._notice_scroll.ensure_control_visible(row)
	await process_frame
	dialog.update("notices", [])
	for frame in 4:
		await process_frame
	check("notice-removal-keeps-focused-row-visible", row.has_focus()
		and dialog._notice_scroll.get_global_rect().grow(1).encloses(row.get_global_rect()))
	dialog.set_pointer(true)
	dialog.update("notices", notices)
	for frame in 4:
		await process_frame
	dialog._notice_scroll.scroll_vertical = 100
	await process_frame
	old_offset = dialog._notice_scroll.scroll_vertical
	notices[0].id = "changed-again"
	dialog.update("notices", notices)
	for frame in 4:
		await process_frame
	check("notice-update-preserves-pointer-scroll", old_offset > 0 and dialog._notice_scroll.scroll_vertical == old_offset)
	dialog.close()
	await process_frame


func _check_live_tip(parent: Control, supplied: bool, pointer: bool) -> void:
	var tips: Array[Dictionary] = []
	var options: Dictionary = {}
	if supplied:
		options.show_tip = func(owner: Control, title: String, description: String) -> void:
			tips.append({"owner": owner, "title": title, "text": description})
	var dialog := _new_dialog(parent, options)
	dialog.set_pointer(pointer)
	dialog.open()
	await process_frame
	var owner := dialog.way_selector
	if pointer:
		var motion := InputEventMouseMotion.new()
		motion.position = owner.get_global_rect().get_center()
		motion.global_position = motion.position
		root.push_input(motion, true)
	else:
		owner.grab_focus()
	await process_frame
	var prefix := "live-tip-%s-%s-" % [supplied, pointer]
	check(prefix + "initial", _tip_matches(dialog, tips, owner, "Works without setup", supplied))
	var initial_count := tips.size()
	dialog.update("ways", example("ways-problem").value)
	check(prefix + "updated", _tip_matches(dialog, tips, owner, "This network cannot reach the website.", supplied)
		and (not supplied or tips.size() == initial_count + 1))
	# Refreshing a different selector must leave the current tip alone.
	var count := tips.size()
	var old_tip := dialog._tip
	dialog.update("networks", example("networks-warning").value)
	check(prefix + "other-owner-unchanged", tips.size() == count and dialog._tip == old_tip
		and _tip_matches(dialog, tips, owner, "This network cannot reach the website.", supplied))
	dialog.update("ways", example("ways-empty").value)
	check(prefix + "empty", tips.size() == count if supplied else not is_instance_valid(dialog._tip))
	dialog.close()
	await process_frame


func _tip_matches(dialog: Dialog, tips: Array[Dictionary], owner: Control, expected: String, supplied: bool) -> bool:
	if supplied:
		return not tips.is_empty() and tips.back().owner == owner and tips.back().text == expected
	return is_instance_valid(dialog._tip) and dialog._tip.is_visible_in_tree() and dialog._tip_owner == owner \
		and dialog._tip_text.text == expected


func _check_live_content(parent: Control) -> void:
	for forward_early in [false, true]:
		await _check_registered_press_modes(parent, forward_early)
	await _check_network_option_list(parent)
	await _check_player_focus_update(parent)
	for supplied in [false, true]:
		for pointer in [false, true]:
			await _check_new_tip(parent, supplied, pointer)
		await _check_tip_owner_conflict(parent, supplied)


func _check_registered_press_modes(parent: Control, forward_early: bool) -> void:
	var game: GameInput = ForwardingGame.new() if forward_early else GameInput.new()
	game.size = parent.size
	parent.add_child(game)
	for own_input in [false, true]:
		var dialog := _new_dialog(parent, {"own_input": own_input})
		game.dialog = dialog
		var order := 0
		for checkbox in [false, true]:
			for mode in [BaseButton.ACTION_MODE_BUTTON_PRESS, BaseButton.ACTION_MODE_BUTTON_RELEASE]:
				var button: BaseButton = CheckBox.new() if checkbox else Button.new()
				button.action_mode = mode
				dialog.places.add_row("button%d" % order, order, "players", func() -> Control:
					if forward_early:
						var container := VBoxContainer.new()
						container.add_child(button)
						return container
					return button)
				order += 1
		dialog.open()
		await process_frame
		for index in order:
			var control: Control = dialog._place_pages.players.get_node("button%d" % index)
			var button := (control.get_child(0) if forward_early else control) as BaseButton
			var presses: Array[bool] = []
			button.pressed.connect(func() -> void: presses.append(true))
			button.grab_focus()
			await process_frame
			var prefix := "registered-press-once-%s-%s-%s-%s" % [forward_early, own_input, button is CheckBox, button.action_mode]
			for attempt in 2:
				root.push_input(_key(KEY_SPACE, true))
				await process_frame
				root.push_input(_key(KEY_SPACE, false))
				check(prefix + "-%d" % attempt, presses.size() == attempt + 1
					and (not button is CheckBox or button.button_pressed == (attempt == 0)))
				await process_frame
			var count := presses.size()
			var was_pressed := button.button_pressed
			_tap_key(KEY_K)
			check(prefix + "-custom-binding", presses.size() == count + 1
				and (not button is CheckBox or button.button_pressed != was_pressed))
			await process_frame
		dialog.close()
		await process_frame
	game.free()


func _check_network_option_list(parent: Control) -> void:
	var dialog := _new_dialog(parent, {"internet": true})
	var chosen: Dictionary = dialog._chosen("networks")
	var sent: Array[Dictionary] = []
	dialog.command.connect(func(name: String, args: Dictionary) -> void:
		if name == "choose_network":
			sent.append(args))
	dialog.open()
	dialog._open_list("networks")
	dialog.setup({"internet": true})
	check("unchanged-internet-option-keeps-list", dialog._list_section == "networks" and dialog._list_entries.size() == 7)
	var internet := dialog._list_entries.back() as Button
	internet.grab_focus()
	dialog.setup({"internet": false})
	check("internet-option-change-closes-network-list", dialog._list_section.is_empty())
	if dialog._list_section == "networks":
		internet.grab_focus()
		_tap_key(KEY_ENTER)
	check("internet-option-change-cannot-choose-filtered-entry", sent.is_empty()
		and dialog._join_data("networks").entries.size() == 6 and dialog._chosen("networks") == chosen)
	dialog.close()
	await process_frame


func _check_player_focus_update(parent: Control) -> void:
	parent.size = Vector2(1920, 1080)
	var dialog := _new_dialog(parent)
	for index in 8:
		dialog.places.add_player_row("person%d" % index, index, "marta", _tall_button)
	dialog.places.add_row("row", 10, "players", _place_button.bind("Registered"))
	dialog.open()
	await process_frame
	var row := dialog._place_pages.players.get_node("row") as Button
	var pressed: Array[bool] = []
	row.pressed.connect(func() -> void: pressed.append(true))
	row.grab_focus()
	await process_frame
	var people: Dictionary = example("players-playing").value
	dialog.update("players", people)
	for frame in 6:
		await process_frame
	check("player-join-reveals-focused-row", row.has_focus()
		and dialog._notice_scroll.get_global_rect().grow(1).encloses(row.get_global_rect()))
	_tap_key(KEY_ENTER)
	check("player-join-focused-row-accepts", pressed.size() == 1)
	dialog._notice_scroll.ensure_control_visible(row)
	await process_frame
	dialog.scroll(-1)
	await process_frame
	var old_offset := dialog._notice_scroll.scroll_vertical
	people.people[0].line = "Changed"
	dialog.update("players", people)
	for frame in 6:
		await process_frame
	check("player-update-preserves-deliberate-scroll", row.has_focus() and dialog._notice_scroll.scroll_vertical == old_offset
		and not dialog._notice_scroll.get_global_rect().intersects(row.get_global_rect()))
	dialog._notice_scroll.ensure_control_visible(row)
	await process_frame
	dialog.update("players", example("players-empty").value)
	for frame in 6:
		await process_frame
	check("player-leave-keeps-focused-row-visible", row.has_focus()
		and dialog._notice_scroll.get_global_rect().grow(1).encloses(row.get_global_rect()))
	dialog.set_pointer(true)
	dialog.update("players", people)
	for frame in 6:
		await process_frame
	dialog._notice_scroll.scroll_vertical = 100
	await process_frame
	old_offset = dialog._notice_scroll.scroll_vertical
	people.people[0].line = "Changed again"
	dialog.update("players", people)
	for frame in 6:
		await process_frame
	check("player-update-preserves-pointer-scroll", old_offset > 0 and dialog._notice_scroll.scroll_vertical == old_offset)
	dialog.close()
	await process_frame


func _check_new_tip(parent: Control, supplied: bool, pointer: bool) -> void:
	var tips: Array[Dictionary] = []
	var options: Dictionary = {}
	if supplied:
		options.show_tip = func(owner: Control, title: String, description: String) -> void:
			tips.append({"owner": owner, "title": title, "text": description})
	var dialog := _new_dialog(parent, options)
	dialog.update("networks", example("networks-empty").value)
	dialog.update("ways", example("ways-empty").value)
	dialog.set_pointer(pointer)
	dialog.open()
	await process_frame
	var owner := dialog.way_selector
	if pointer:
		var motion := InputEventMouseMotion.new()
		motion.position = owner.get_global_rect().get_center()
		motion.global_position = motion.position
		root.push_input(motion, true)
	else:
		owner.grab_focus()
	await process_frame
	var prefix := "new-tip-%s-%s-" % [supplied, pointer]
	check(prefix + "initially-empty", tips.is_empty() and not is_instance_valid(dialog._tip))
	dialog.update("ways", example("ways-problem").value)
	check(prefix + "appears", _tip_matches(dialog, tips, owner, "This network cannot reach the website.", supplied))
	# An empty-to-nonempty update on the other selector must not steal a visible tip.
	var count := tips.size()
	var old_tip := dialog._tip
	dialog.update("networks", example("networks-warning").value)
	check(prefix + "other-owner-unchanged", tips.size() == count and dialog._tip == old_tip
		and _tip_matches(dialog, tips, owner, "This network cannot reach the website.", supplied))
	dialog.update("ways", example("ways-empty").value)
	dialog._open_list("networks")
	await process_frame
	count = tips.size()
	dialog.update("ways", example("ways-problem").value)
	check(prefix + "closed-selector-hidden-during-list", dialog._tip_owner != owner and tips.size() == count)
	dialog.close()
	await process_frame


func _check_tip_owner_conflict(parent: Control, supplied: bool) -> void:
	var tips: Array[Dictionary] = []
	var options: Dictionary = {"own_input": false}
	if supplied:
		options.show_tip = func(owner: Control, title: String, description: String) -> void:
			tips.append({"owner": owner, "title": title, "text": description})
	var dialog := _new_dialog(parent, options)
	dialog.update("ways", example("ways-empty").value)
	dialog.update("networks", example("networks-warning").value)
	dialog.open()
	await process_frame
	dialog.way_selector.grab_focus()
	var motion := InputEventMouseMotion.new()
	motion.position = dialog.network_selector.get_global_rect().get_center()
	motion.global_position = motion.position
	root.push_input(motion, true)
	await process_frame
	var old_tip := dialog._tip
	var count := tips.size()
	var description: String = dialog.network_selector.get_meta("tip").text
	check("new-tip-other-hover-owner-initial-%s" % supplied,
		_tip_matches(dialog, tips, dialog.network_selector, description, supplied))
	dialog.update("ways", example("ways-problem").value)
	check("new-tip-other-hover-owner-kept-%s" % supplied, tips.size() == count and dialog._tip == old_tip
		and _tip_matches(dialog, tips, dialog.network_selector, description, supplied))
	dialog.close()
	await process_frame
