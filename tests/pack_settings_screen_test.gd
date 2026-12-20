extends SceneTree

const PackSettings = preload("res://shell/storage/pack_settings.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")
const PackSettingsScreen = preload("res://shell/ui/pack_settings_screen.gd")
const SETTINGS_SCENE = preload("res://shell/ui/pack_settings_screen.tscn")
const MANIFEST_PATH: String = "res://scripts/demo-pack-fields.json"

var _passed: int
var _failed: int


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST_PATH))
	var schema: Array = manifest["settings"]
	var presets: Array = manifest["presets"]
	var screen := SETTINGS_SCENE.instantiate() as PackSettingsScreen
	root.add_child(screen)
	screen.present(manifest)
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if not args.is_empty():
		await _screenshot(args[0], screen, "--scrolled" in args)
		return
	_check(SettingsSchema.valid_settings(schema, 3) and SettingsSchema.valid_presets(presets, schema),
		"format-3 demo settings and presets are valid")
	var stored: Dictionary = {"web_hints": false, "render_scale": 9, "removed": true, "sound_enabled": false}
	_check(PackSettings.save("resolution", stored) == OK, "writes a saved-value fixture")
	var resolved: Dictionary = PackSettings.load_values("resolution", schema, 3, presets)
	_check(not resolved.has("web_hints") and not resolved.has("removed") and resolved["render_scale"] == 1.0
		and resolved["sound_enabled"] == false and resolved["show_digest"] == true,
		"resolution drops web-only, removed and invalid saved values and keeps valid overrides")
	_test_large_offset_resolution()
	var fields: VBoxContainer = screen.get_node("%Fields")
	var groups: PackedStringArray = []
	for group: Node in fields.get_children():
		groups.append(group.name)
	_check(groups == PackedStringArray(SettingsSchema.GROUPS), "groups follow the declared order")
	var advanced: VBoxContainer = fields.get_node_or_null("advanced/Rows")
	_check(advanced != null and not advanced.visible, "Advanced starts collapsed")
	_check(screen.find_child("web_hints", true, false) == null, "web-only item is absent from the native screen")
	if advanced == null:
		_finish()
		return
	var display: VBoxContainer = fields.get_node("display/Rows")
	_check(display.get_child(0).name == "image_quality" and display.get_child(1).name == "render_scale",
		"settings keep their schema order within a group")
	var labels: PackedStringArray = []
	for label: Label in fields.find_children("*", "Label", true, false):
		labels.append(label.text)
	_check("Everyone" in labels and "Reconnect" in labels and "Live" in labels and "FPS" in labels
		and "Sharpness" in labels, "impact, host scope and applies tags are shown")
	await _test_layout(screen)
	var toggle: Button = fields.get_node("advanced/Toggle")
	toggle.pressed.emit()
	_check(advanced.visible and toggle.text == "Hide advanced", "Show advanced expands the section")
	toggle.pressed.emit()
	_check(not advanced.visible, "Hide advanced collapses the section")
	var motion: CheckButton = fields.find_child("smooth_motion", true, false).find_child("Value", true, false)
	var quality_row: Control = fields.find_child("image_quality", true, false)
	var scale_row: Control = fields.find_child("render_scale", true, false)
	var quality: OptionButton = quality_row.find_child("Value", true, false)
	_check(quality_row.visible and scale_row.visible, "both dependent settings start visible")
	motion.button_pressed = false
	_check(not quality_row.visible and not scale_row.visible, "visibility is transitive through a hidden dependency")
	motion.button_pressed = true
	quality.select(0)
	quality.item_selected.emit(0)
	_check(quality_row.visible and not scale_row.visible, "visibleWhen checks the dependency's current value")
	quality.select(1)
	quality.item_selected.emit(1)
	_check(scale_row.visible, "matching the dependency restores visibility")
	var preset_panel: Control = screen.get_node("%Presets")
	var balanced: Button = preset_panel.find_child("balanced", true, false)
	var saver: Button = preset_panel.find_child("battery_saver", true, false)
	_check(balanced.button_pressed and not saver.button_pressed, "initial preset selection matches native defaults")
	saver.pressed.emit()
	_check(saver.button_pressed and not balanced.button_pressed and not motion.button_pressed and not scale_row.visible,
		"preset applies controls, visibility and selection")
	var values: Dictionary = PackSettings.load_values(manifest["packId"], schema, 3, presets)
	_check(values["smooth_motion"] == false and values["image_quality"] == "low" and values["render_scale"] == 0.5
		and not values.has("web_hints") and values["shared_effects"] == true,
		"preset persists only its native values, including hidden settings")
	motion.button_pressed = true
	_check(not saver.button_pressed and not balanced.button_pressed, "editing a preset value clears its selection")
	balanced.pressed.emit()
	_check(balanced.button_pressed and scale_row.visible, "another preset restores matching values")
	saver.pressed.emit()
	var reset: Button = screen.get_node("%Reset")
	reset.pressed.emit()
	_check(balanced.button_pressed and motion.button_pressed and scale_row.visible
		and PackSettings.load_values(manifest["packId"], schema, 3, presets) == PackSettings.resolve(schema, {}, 3, presets),
		"reset restores native defaults, visibility and preset selection")
	# A preset consisting only of web values has no effect on this shell.
	var web_only_manifest: Dictionary = manifest.duplicate(true)
	web_only_manifest["presets"].append({"id": "browser", "label": "Browser", "values": {"web_hints": true}})
	screen.present(web_only_manifest)
	_check(preset_panel.find_child("browser", true, false) == null, "web-only preset is absent")
	_check(not fields.get_node("advanced/Rows").visible, "present resets Advanced to collapsed")
	await _test_compact_presets(screen, manifest)
	_test_range_matching(screen)
	screen.present({"packId": "legacy", "settings": [{"key": "music", "type": "bool", "label": "Music", "default": true}]})
	_check(not screen.get_node("%Sidebar").visible and screen.get_node("%Note").visible
		and fields.get_child(0) is CheckButton and reset.get_parent().name == "Body",
		"legacy manifest without presets still presents after a compact format-3 screen")
	_test_legacy_presets(screen)
	_finish()


func _test_large_offset_resolution() -> void:
	var schema: Array = [{"key": "amount", "type": "range", "label": "Amount", "default": 2251799813685248,
		"min": 2251799813685248, "max": 2251799813685268, "step": 2}]
	for value: int in [2251799813685249, 2251799813685247, 2251799813685270]:
		var result: Error = PackSettings.save("large-offset-resolution", {"amount": value})
		var resolved: Dictionary = PackSettings.load_values("large-offset-resolution", schema)
		_check(result == OK and resolved["amount"] == schema[0]["default"],
			"large-offset resolution replaces invalid saved value %d with the default" % value)
	var result: Error = PackSettings.save("large-offset-resolution", {"amount": 2251799813685268})
	_check(result == OK and PackSettings.load_values("large-offset-resolution", schema)["amount"] == 2251799813685268,
		"large-offset resolution keeps a valid saved endpoint")


func _test_legacy_presets(screen: PackSettingsScreen) -> void:
	var fields: VBoxContainer = screen.get_node("%Fields")
	for value: Variant in [null, "stray"]:
		var label: String = "Legacy " + str(value)
		screen.present({"format": 2, "packId": "legacy", "presets": value,
			"settings": [{"key": "music", "type": "bool", "label": label, "default": true}]})
		var row: CheckButton = fields.get_child(0) as CheckButton if fields.get_child_count() == 1 else null
		_check(row != null and row.text == label and not screen.get_node("%Sidebar").visible
			and screen.get_node("%Presets").get_child_count() == 0 and screen.get_node("%Note").visible,
			"legacy screen ignores stray presets of type %s" % type_string(typeof(value)))


func _test_layout(screen: PackSettingsScreen) -> void:
	var sections: BoxContainer = screen.get_node("%Sections")
	var sidebar: VBoxContainer = screen.get_node("%Sidebar")
	var fields: VBoxContainer = screen.get_node("%Fields")
	root.size = Vector2i(1280, 720)
	await process_frame
	await process_frame
	_check(not sections.vertical and sidebar.get_global_rect().end.x <= fields.get_global_rect().position.x,
		"landscape places presets left of settings")
	await _test_phone_landscape(screen)
	root.size = Vector2i(1280, 720)
	await process_frame
	await process_frame
	_check(sidebar.get_parent() == sections and sidebar.size.x == 260
		and screen.get_node("%Reset").get_parent().name == "Body",
		"desktop restores the original sidebar and Reset bar after a compact layout")
	root.size = Vector2i(720, 1280)
	await process_frame
	await process_frame
	_check(sections.vertical and sidebar.get_global_rect().end.y <= fields.get_global_rect().position.y,
		"portrait places presets above settings")
	_check(screen.get_node("%Reset").get_parent().name == "Body", "portrait restores the full-width Reset button")
	var large_targets: bool = true
	for control: Control in screen.find_children("*", "BaseButton", true, false):
		if control.is_visible_in_tree() and control.get_global_rect().size.y < 44:
			large_targets = false
	for slider: HSlider in screen.find_children("*", "HSlider", true, false):
		if slider.is_visible_in_tree() and slider.get_global_rect().size.y < 44:
			large_targets = false
	_check(large_targets, "visible button and slider touch targets are at least 44 pixels tall")
	var help_drawn: bool = false
	for label: Label in fields.find_children("*", "Label", true, false):
		if label.text == "Keep animations smooth during replay.":
			help_drawn = label.get_visible_line_count() > 0
	_check(help_drawn, "wrapped help has a visible line")
	root.size = Vector2i(1080, 2400)
	await process_frame
	await process_frame
	_check(sections.vertical and sidebar.get_global_rect().end.y <= fields.get_global_rect().position.y
		and _fully_visible(screen.get_node("%Reset"), screen.get_node("SafeArea")),
		"phone portrait stacks the presets and keeps Reset accessible")


func _test_phone_landscape(screen: PackSettingsScreen) -> void:
	root.size = Vector2i(2400, 1080)
	await process_frame
	await process_frame
	var area: Control = screen.get_node("SafeArea")
	var header: HBoxContainer = screen.find_child("Header", true, false)
	var back: Button = screen.get_node("%Back")
	var reset: Button = screen.get_node("%Reset")
	var note: Label = screen.find_child("SessionNote", true, false)
	var sidebar: VBoxContainer = screen.get_node("%Sidebar")
	var presets: VBoxContainer = screen.get_node("%Presets")
	var fields: VBoxContainer = screen.get_node("%Fields")
	var scroll: ScrollContainer = screen.find_child("Scroll", true, false)
	var preset_scroll: Control = sidebar.get_parent() if sidebar.get_parent() is ScrollContainer else scroll
	print("Phone landscape layout: %.1fx%.1f units, settings viewport %.1fx%.1f units" % [
		area.size.x, area.size.y, scroll.size.x, scroll.size.y,
	])
	_check(area.size.y <= 440 and area.size.x >= 800 and area.size.x <= 960, "phone landscape uses a short logical layout")
	_check(header.is_ancestor_of(reset) and _fully_visible(header, area) and _fully_visible(back, header)
		and _fully_visible(reset, header), "phone landscape keeps Back and Reset in the visible header")
	_check(_fully_visible(presets, preset_scroll), "phone landscape shows both presets without scrolling")
	_check(presets.size.x >= 160, "phone landscape preset buttons fill the rail width")
	_check(_fully_visible(note, header) and note.get_visible_line_count() == 1,
		"phone landscape shows the next-session note on one line")
	var visible_rows: int = 0
	for row: PanelContainer in fields.find_children("*", "PanelContainer", true, false):
		if _fully_visible(row, scroll):
			visible_rows += 1
	print("Phone landscape fully visible settings rows: %d" % visible_rows)
	_check(scroll.scroll_vertical == 0 and visible_rows >= 2, "phone landscape shows at least two complete setting rows without scrolling")
	var targets: bool = true
	var horizontal: bool = true
	for control: Control in area.find_children("*", "Control", true, false):
		if not control.is_visible_in_tree():
			continue
		if control is BaseButton or control is HSlider:
			targets = targets and control.size.x >= 44 and control.size.y >= 44
		if not _fits_horizontally(control, area):
			horizontal = false
		var parent: Node = control.get_parent()
		while parent != area:
			if parent is ScrollContainer and not _fits_horizontally(control, parent):
				horizontal = false
			parent = parent.get_parent()
	_check(targets, "phone landscape touch targets are at least 44 layout units")
	_check(horizontal, "phone landscape has no horizontal overflow")
	await _expand_and_scroll(screen)
	var digest: Control = fields.find_child("show_digest", true, false)
	_check(_fully_visible(digest, scroll) and scroll.scroll_vertical > 0,
		"phone landscape scrolls to the expanded Advanced setting")
	_check(_fully_visible(presets, preset_scroll) and _fully_visible(reset, header),
		"presets and Reset remain accessible at the bottom of the settings list")
	var advanced_toggle: Button = fields.get_node("advanced/Toggle")
	advanced_toggle.pressed.emit()
	scroll.scroll_vertical = 0
	root.size = Vector2i(890, 400)
	await process_frame
	await process_frame
	_check(header.is_ancestor_of(reset), "a short desktop window uses the same compact layout")
	root.size = Vector2i(640, 360)
	await process_frame
	await process_frame
	_check(_fully_visible(note, area) and note.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING
		and not note.clip_text and note.get_line_count() > 0 and note.get_visible_line_count() == note.get_line_count(),
		"640x360 next-session note is fully drawn without trimming")
	_check(_fully_visible(back, area) and _fully_visible(reset, area), "640x360 keeps Back and Reset inside the viewport")


func _expand_and_scroll(screen: PackSettingsScreen) -> void:
	var advanced: Button = screen.get_node("%Fields/advanced/Toggle")
	advanced.pressed.emit()
	await process_frame
	await process_frame
	var scroll: ScrollContainer = screen.find_child("Scroll", true, false)
	scroll.scroll_vertical = int(ceilf(scroll.get_v_scroll_bar().max_value))
	await process_frame
	await process_frame


func _test_compact_presets(screen: PackSettingsScreen, manifest: Dictionary) -> void:
	root.size = Vector2i(2400, 1080)
	var six_presets: Dictionary = manifest.duplicate(true)
	for index: int in range(2, 6):
		six_presets["presets"].append({"id": "preset_%d" % index, "label": "Preset %d" % index,
			"hint": "One line of help", "values": {"smooth_motion": true}})
	screen.present(six_presets)
	await process_frame
	await process_frame
	var rail: ScrollContainer = screen.get_node("%PresetScroll")
	var scroll: ScrollContainer = screen.find_child("Scroll", true, false)
	rail.scroll_vertical = int(ceilf(rail.get_v_scroll_bar().max_value))
	await process_frame
	await process_frame
	var last: Button = rail.find_child("preset_5", true, false)
	_check(rail.scroll_vertical > 0 and _fully_visible(last, rail) and scroll.scroll_vertical == 0,
		"all six presets are reachable by scrolling the rail independently")
	var no_native_presets: Dictionary = manifest.duplicate(true)
	no_native_presets["presets"] = [{"id": "web", "label": "Web", "values": {"web_hints": false}}]
	screen.present(no_native_presets)
	await process_frame
	await process_frame
	_check(not rail.visible and _fully_visible(screen.get_node("%SessionNote"), screen.find_child("Header", true, false)),
		"compact layout hides the empty preset rail and keeps the next-session note")


func _fully_visible(control: Control, viewport: Control) -> bool:
	return control.is_visible_in_tree() and viewport.get_global_rect().grow(1.0).encloses(control.get_global_rect())


func _fits_horizontally(control: Control, viewport: Control) -> bool:
	var rect: Rect2 = control.get_global_rect()
	var bounds: Rect2 = viewport.get_global_rect().grow(1.0)
	return rect.position.x >= bounds.position.x and rect.end.x <= bounds.end.x


func _test_range_matching(screen: PackSettingsScreen) -> void:
	var schema: Array = [
		{"key": "amount", "type": "range", "label": "Amount", "default": 0.1, "min": 0.1, "max": 0.5, "step": 0.2},
		{"key": "details", "type": "bool", "label": "Details", "default": true,
			"visibleWhen": {"key": "amount", "equals": 0.3}},
	]
	var manifest: Dictionary = {"format": 3, "packId": "range-matching", "settings": schema,
		"presets": [{"id": "decimal", "label": "Decimal", "values": {"amount": 0.3}}]}
	screen.present(manifest)
	var slider: HSlider = screen.find_child("amount", true, false).find_child("Value", true, false)
	var details: Control = screen.find_child("details", true, false)
	var preset: Button = screen.find_child("decimal", true, false)
	slider.value = 1
	_check(details.visible and preset.button_pressed, "decimal slider step matches its visibility rule and preset")
	screen.present(manifest)
	_check(screen.find_child("details", true, false).visible and screen.find_child("decimal", true, false).button_pressed,
		"decimal step still matches after saving and reloading")


func _screenshot(path: String, screen: PackSettingsScreen, scrolled: bool) -> void:
	# Capture after container layout and a rendered frame have both completed.
	await process_frame
	await process_frame
	if scrolled:
		await _expand_and_scroll(screen)
		var scroll: ScrollContainer = screen.find_child("Scroll", true, false)
		var digest: Control = screen.get_node("%Fields").find_child("show_digest", true, false)
		if not _fully_visible(digest, scroll) or scroll.scroll_vertical == 0:
			printerr("FAIL  screenshot did not reach the expanded Advanced setting")
			quit(1)
			return
	await RenderingServer.frame_post_draw
	var image: Image = root.get_texture().get_image()
	var result: Error = image.save_png(path)
	print("Screenshot %s: %dx%d (%s)" % [path, image.get_width(), image.get_height(), error_string(result)])
	quit(int(result != OK))


func _finish() -> void:
	print("Pack settings screen cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _check(passed: bool, message: String) -> void:
	if passed:
		_passed += 1
		print("PASS  " + message)
	else:
		_failed += 1
		printerr("FAIL  " + message)
