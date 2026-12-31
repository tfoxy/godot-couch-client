extends Control
## Shared, script-only host dialog. Its caller owns the data and handles commands.

signal command(name: String, args: Dictionary)
signal closed

const Catalogue := preload("catalogue.gd")
const Palette := preload("palette.gd")
const Sections := preload("sections.gd")
const ButtonPart := preload("button_part.gd")
const RailMark := preload("rail_mark.gd")
const Places := preload("places.gd")
const Players := preload("pages/players.gd")
const Textures := preload("pages/textures.gd")
const Mods := preload("pages/mods.gd")
const CouchPlay := preload("pages/couch_play.gd")
const Help := preload("pages/help.gd")
const Builtins := preload("pages/builtins.gd")
const NETWORK_ICONS := {"ethernet": "eth", "wifi": "wifi", "vpn": "vpn", "name": "name",
	"fixed": "name", "internet": "net", "other": "net"}
const OPTIONS := {"look": TYPE_DICTIONARY, "language": TYPE_STRING, "game": TYPE_STRING,
	"own_input": TYPE_BOOL, "internet": TYPE_BOOL, "make_button": TYPE_CALLABLE, "play_sound": TYPE_CALLABLE,
	"show_tip": TYPE_CALLABLE, "report": TYPE_CALLABLE, "help": TYPE_ARRAY,
	"solo": TYPE_BOOL, "focus": TYPE_STRING}

var options: Dictionary = {"look": {}, "language": "en", "game": "", "own_input": true,
	"internet": false, "solo": false, "focus": "rail"}
var sections := Sections.new()
var places := Places.new()
var colours: Dictionary = Palette.resolve({})
var unit: float = 1.0
var pages: Array[Dictionary] = []
var selected_page := ""

var cover: ColorRect
var left: Control
var network_selector: Button
var way_selector: Button
var code_panel: ColorRect
var address_panel: Panel
var panel: Panel
var rail: Control
var page: Panel
var page_body: Control
var heading: Label
var close_button: Control

var _catalogue := Catalogue.new()
var _icons: Dictionary = {}
var _rail_entries: Dictionary = {}
var _rail_scroll: ScrollContainer
var _address: Label
var _copy: Control
var _help: Control
var _copy_payload := ""
var _copy_result := ""
var _copy_timer: Timer
var _qr: TextureRect
var _code_title: Label
var _code_message: Label
var _code_text: Label
var _code_action: Control
var _code_rows: Array = []
var _last_code_action: Variant = null
var _dropdown_cover: Control
var _dropdown: Panel
var _dropdown_scroll: ScrollContainer
var _dropdown_rows: Control
var _list_section := ""
var _list_entries: Array[Button] = []
var _notice_scroll: ScrollContainer
var _notice_stack: VBoxContainer
var _page_stack: VBoxContainer
var _place_pages: Dictionary = {}
var _player_parts: Dictionary = {}
var _tip: Panel
var _tip_owner: Control
var _hovered_tip_owner: Control
var _tip_title: Label
var _tip_text: Label
var _help_open := false
var _players: Players
var _textures: Textures
var _mods: Mods
var _couch_play: CouchPlay
var _help_page: Help
var _builtin_pages: Builtins
var _code_play_icon: TextureRect
var _copy_requests: Array[Dictionary] = []
var _back: Control
var _close_icon: TextureRect
var _bold_font: Font
var _opened := false
var _closed := false
var _pointer := false
var _previous_focus: Control
var _last_focus: Control
var _last_order: Array[Control] = []
var _down: Dictionary = {}
var _used: Array[String] = []
var _axis_directions: Dictionary = {}
var _held_mouse: Dictionary = {}
var _native_press_id := ""
var _native_press_target: Control
var _accepted_presses: Dictionary = {}
var _native_release_target: Control
var _dispatch_input: Variant = null
var _resize_scroll: Dictionary = {}
var _pending_page_scroll := -1
var _reveal_retries := 0
var _opening := false
var _sounding := false
var _closing_input := ""
var _waiting_release := ""
var _last_activation_frame := -1
# The input whose press has already closed a level. A game may bind it to several actions.
var _cancelled_input := ""
# A game that owns the input does not report the mouse again after Tab was used beside it.
var _walked_from_pointer := false
var _path_order: Array[Control] = []
var _path_page := ""


func _init() -> void:
	_builtin_pages = Builtins.new(self)
	_builtin_pages.register()


func setup(given: Dictionary) -> void:
	var previous_maker: Variant = options.get("make_button")
	var previous_internet: bool = options.internet
	for key in OPTIONS:
		if not given.has(key):
			continue
		if typeof(given[key]) != OPTIONS[key]:
			push_warning("Host dialog: wrong type for option " + key)
			continue
		if key == "look" and not _valid_look(given[key]):
			continue
		if key == "help":
			var invalid := Sections._invalid_field(given[key], Sections.HELP, "help")
			if not invalid.is_empty():
				push_warning("Host dialog: wrong type at " + invalid)
				continue
			options[key] = Sections._known_fields(given[key], Sections.HELP)
		else:
			options[key] = given[key]
	colours = Palette.resolve(options.look)
	_load_texts()
	if is_node_ready():
		if previous_internet != options.internet and _list_section == "networks":
			_close_list()
		_apply_look()
		if previous_maker != options.get("make_button"):
			_close_list()
			for control in [_copy, _help, close_button, _back, _code_action]:
				if is_instance_valid(control):
					control.get_parent().remove_child(control)
					control.queue_free()
			_code_action = null
			_last_code_action = null
			_make_fixed_actions()
		_refresh_fixed_captions()
		_refresh_list_texts()
		_refresh()
		retake_focus()


func update(section: String, value: Variant) -> void:
	var before: Variant = sections.values.get(section)
	# Before `open` nothing is shown, and `open` draws every section once.
	if sections.replace(section, value) and _opened and before != sections.values[section]:
		if section == _list_section:
			_close_list()
		_refresh(section)
		retake_focus()


func open() -> void:
	if _opened or _closed or not is_node_ready():
		return
	_previous_focus = get_viewport().gui_get_focus_owner()
	_opened = true
	selected_page = ""
	_opening = true
	_refresh()
	_build_places()
	_opening = false
	_sync_heading()
	_layout()
	show()
	retake_focus()
	_builtin_pages.focus_after_refresh()
	_sounding = true
	command.emit("opened", {})


func close() -> void:
	if _closed:
		return
	_closed = true
	_waiting_release = _closing_input
	_close_list()
	_hide_tip()
	if is_instance_valid(_copy_timer):
		_copy_timer.stop()
	hide()
	if is_instance_valid(_previous_focus) and _previous_focus.is_visible_in_tree():
		_previous_focus.grab_focus()
	if _opened:
		command.emit("closed", {})
		closed.emit()
	if _waiting_release.is_empty():
		queue_free()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	focus_mode = Control.FOCUS_ALL
	layout_direction = Control.LAYOUT_DIRECTION_LTR
	_localize_control(self)
	get_viewport().gui_focus_changed.connect(_focus_changed)
	get_window().focus_exited.connect(_window_focus_lost)
	_load_texts()
	cover = ColorRect.new()
	cover.name = "Cover"
	add_child(cover)
	cover.gui_input.connect(_on_cover_input)
	left = Control.new()
	left.name = "Join"
	add_child(left)
	network_selector = _make_selector("Network", left, "networks")
	way_selector = _make_selector("Way", left, "ways")
	code_panel = ColorRect.new()
	code_panel.name = "Code"
	code_panel.color = Color.WHITE
	code_panel.clip_contents = true
	left.add_child(code_panel)
	address_panel = _add_panel(left, "Address")
	_address = _wrap_label(address_panel, "Text")
	_qr = TextureRect.new()
	_qr.name = "Raster"
	_qr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_qr.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_qr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	code_panel.add_child(_qr)
	_code_title = _wrap_label(code_panel, "Title")
	_code_message = _wrap_label(code_panel, "Message")
	_code_text = _wrap_label(code_panel, "Text")
	_code_play_icon = _add_icon(code_panel, "PlayIcon", "play")
	_code_play_icon.hide()
	panel = _add_panel(self, "Panel")
	_rail_scroll = ScrollContainer.new()
	_rail_scroll.name = "RailScroll"
	_rail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(_rail_scroll)
	rail = Control.new()
	rail.name = "Rail"
	rail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_scroll.add_child(rail)
	page = _add_panel(panel, "Page")
	heading = _wrap_label(page, "Heading")
	_make_fixed_actions()
	_copy_timer = Timer.new()
	_copy_timer.one_shot = true
	_copy_timer.wait_time = 1.5
	_copy_timer.timeout.connect(_clear_copy_feedback)
	add_child(_copy_timer)
	page_body = Control.new()
	page_body.name = "Body"
	page.add_child(page_body)
	_notice_scroll = ScrollContainer.new()
	_notice_scroll.name = "Notices"
	_notice_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page_body.add_child(_notice_scroll)
	_builtin_pages.prepare()
	_dropdown_cover = Control.new()
	_dropdown_cover.name = "ListCover"
	add_child(_dropdown_cover)
	_dropdown_cover.gui_input.connect(_on_list_cover_input)
	_dropdown_cover.hide()
	_dropdown = _add_panel(self, "List")
	_dropdown.hide()
	_dropdown_scroll = ScrollContainer.new()
	_dropdown_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_dropdown.add_child(_dropdown_scroll)
	_dropdown_rows = Control.new()
	_dropdown_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dropdown_scroll.add_child(_dropdown_rows)
	_apply_look()
	for area in [_rail_scroll, _notice_scroll, _dropdown_scroll]:
		area.get_v_scroll_bar().value_changed.connect(_scroll_changed)
	resized.connect(_resize_layout)
	get_viewport().size_changed.connect(_relayout_code)


func _make_fixed_actions() -> void:
	_accessible(self, text("dialog.title"))
	_copy = _action_button(address_panel, "Copy", "quiet", text("copy"), _request_copy)
	_help = _action_button(address_panel, "Help", "quiet", text("help"), _show_help)
	_close_icon = null
	close_button = _action_button(page, "Close", "close", text("close"), close)
	close_button.tooltip_text = text("close")
	if _button_part(close_button).builtin:
		(close_button as Button).text = ""
		_close_icon = _add_icon(close_button, "Icon", "x")
	_back = _action_button(page, "Back", "icon", text("back"), _back_from_subpage)
	if _button_part(_back).builtin:
		(_back as Button).text = ""
		_add_icon(_back, "Icon", "back")
	_back.hide()


func _refresh_fixed_captions() -> void:
	_accessible(self, text("dialog.title"))
	for pair in [[_help, "help"], [close_button, "close"], [_back, "back"]]:
		var control: Control = pair[0]
		var caption := text(pair[1])
		var part := _button_part(control)
		control.set_meta("button_caption", caption)
		part.set_state(false, false, "" if part.builtin and control != _help else caption)
		_accessible(control, caption)


func _valid_look(look: Dictionary) -> bool:
	for role in Palette.DEFAULTS:
		if not look.has(role):
			continue
		var value: Variant = look[role]
		if not (value is Color or (value is String and Color.html_is_valid(value))):
			push_warning("Host dialog: wrong type for look." + role)
			return false
	if look.has("theme") and not look.theme is Theme:
		push_warning("Host dialog: wrong type for look.theme")
		return false
	return true


func _apply_look() -> void:
	var supplied: Variant = options.look.get("theme")
	theme = supplied if supplied is Theme else null
	# has_font is also true for a theme that only has a default font.
	if supplied is Theme and "bold_font" in supplied.get_font_list("RichTextLabel"):
		_bold_font = supplied.get_font("bold_font", "RichTextLabel")
		return
	var thickened := FontVariation.new()
	thickened.base_font = get_theme_default_font()
	thickened.variation_embolden = 0.6
	_bold_font = thickened


func _load_texts() -> void:
	_catalogue.load_language(options.language)


## All the dialog's words go through this lookup, with named placeholders and number forms.
func text(key: String, args: Dictionary = {}, count: int = -1) -> String:
	return _catalogue.text(key, args, count)


# Every supported locale uses Latin digits for these ungrouped integer counts.
# Disable the engine's automatic translation and system-locale numeral conversion.
func _localize_control(control: Control) -> void:
	if "language" in control:
		control.set("language", _catalogue.tag)
	if "localize_numeral_system" in control:
		control.set("localize_numeral_system", false)
	if "tooltip_auto_translate_mode" in control:
		control.set("tooltip_auto_translate_mode", 2)
	if control.has_method("set_auto_translate_mode"):
		control.call("set_auto_translate_mode", 2)
	elif control.has_method("set_auto_translate"):
		control.call("set_auto_translate", false)


func _asset_path(path: String) -> String:
	var script: Script = _catalogue.get_script()
	return script.resource_path.get_base_dir().path_join(path)


func icon_texture(icon: String) -> Texture2D:
	if _icons.has(icon):
		return _icons[icon]
	var path := _asset_path("icons/%s.png" % icon)
	if not FileAccess.file_exists(path):
		return null
	var image := Image.new()
	if image.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	image.generate_mipmaps()
	var texture := ImageTexture.create_from_image(image)
	_icons[icon] = texture
	return texture


func _add_panel(parent: Control, node_name: String) -> Panel:
	var control := Panel.new()
	control.name = node_name
	parent.add_child(control)
	return control


func _add_label(parent: Control, node_name: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	parent.add_child(label)
	return label


func _add_icon(parent: Control, node_name: String, icon: String) -> TextureRect:
	var control := TextureRect.new()
	control.name = node_name
	control.texture = icon_texture(icon)
	control.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	control.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	control.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	control.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(control)
	return control


func _make_selector(node_name: String, parent: Control, section: String) -> Button:
	var selector := Button.new()
	selector.name = node_name
	selector.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	parent.add_child(selector)
	_wire_button(selector, _open_list.bind(section))
	_add_icon(selector, "Icon", "")
	_add_label(selector, "Title")
	_add_label(selector, "Line")
	_add_icon(selector, "Arrow", "down")
	return selector


func _join_data(section: String) -> Dictionary:
	var value: Dictionary = sections.values.get(section, {})
	return {"chosen": value.get("chosen", ""), "entries": places.join_entries(section,
		value.get("entries", []), options.internet)}


func _chosen(section: String) -> Dictionary:
	var value := _join_data(section)
	for entry in value.entries:
		if entry.get("id", "") == value.get("chosen", ""):
			return entry
	return {}


func _refresh(section: String = "") -> void:
	# Keep a visible focused row visible across any section's page content changes.
	# A deliberately scrolled-away focus or a pointer user's offset stays put.
	var owner := get_viewport().gui_get_focus_owner()
	var reveal := not _pointer and is_instance_valid(owner) and _notice_scroll.is_ancestor_of(owner) \
		and _notice_scroll.is_visible_in_tree() and _notice_scroll.get_global_rect().intersects(owner.get_global_rect())
	var old_scroll := _page_scroll_position()
	var network := _chosen("networks")
	var way := _chosen("ways")
	network_selector.set_meta("empty", network.is_empty())
	way_selector.set_meta("empty", way.is_empty())
	_set_selector(network_selector, NETWORK_ICONS.get(network.get("kind", "other"), "net"),
		network.get("title", text("network.empty")), network.get("line", ""),
		not network.get("warning", "").is_empty())
	_set_tip(network_selector, network.get("title", ""), _network_tip(network))
	_set_selector(way_selector, way.get("icon", "link"), way.get("title", text("way.empty")),
		way.get("line", ""), false)
	var way_tip: String = way.get("reason", "")
	if way_tip.is_empty():
		way_tip = way.get("line", "")
	_set_tip(way_selector, way.get("title", ""), way_tip)
	if section in ["", "code", "networks", "couch_play"]:
		_refresh_code()
	_builtin_pages.refresh(section)
	_refresh_pages()
	# While opening, the pages are still missing: `open` lays everything out once they are there.
	if not _opening:
		_layout()
	_builtin_pages.focus_after_refresh()
	_queue_page_scroll(old_scroll)
	if reveal:
		_schedule_focus_reveal()


func _set_selector(selector: Button, icon: String, title: String, line: String, warn: bool) -> void:
	(selector.get_node("Icon") as TextureRect).texture = icon_texture(icon)
	(selector.get_node("Title") as Label).text = title
	var subtitle := selector.get_node("Line") as Label
	subtitle.text = line
	subtitle.set_meta("role", "warn" if warn else "muted")
	_accessible(selector, title + "\n" + line)


func _refresh_pages() -> void:
	var builtins := _builtin_pages.rail_info()
	pages.clear()
	for registration in Places.ordered(places.pages):
		var id: String = registration.id
		if id in ["couch_play", "players", "textures", "mods"]:
			if builtins.has(id):
				pages.append(builtins[id])
		else:
			pages.append(registration.info)
	var ids: Array[String] = []
	for info in pages:
		var id: String = info.id
		ids.append(id)
		if not _rail_entries.has(id):
			_rail_entries[id] = _make_rail_entry(id)
		var entry: Button = _rail_entries[id]
		(entry.get_node("Icon") as TextureRect).texture = icon_texture(info.icon)
		(entry.get_node("Title") as Label).text = info.title
		(entry.get_node("Value") as Label).text = info.value
		_accessible(entry, info.title + "\n" + info.value)
	for id in _rail_entries.keys():
		if not id in ids:
			var entry: Button = _rail_entries[id]
			rail.remove_child(entry)
			entry.queue_free()
			_rail_entries.erase(id)
	if not selected_page in ids:
		selected_page = ids[0]
	_sync_heading()


func _make_rail_entry(id: String) -> Button:
	var entry := Button.new()
	entry.name = id
	entry.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_wire_button(entry, _choose_page.bind(id))
	rail.add_child(entry)
	var mark := RailMark.new()
	mark.name = "Mark"
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	entry.add_child(mark)
	_add_icon(entry, "Icon", "")
	_add_label(entry, "Title")
	_add_label(entry, "Value")
	return entry


func _page_scroll_position() -> int:
	return _pending_page_scroll if _pending_page_scroll >= 0 else _notice_scroll.scroll_vertical


# Refreshes in the same frame must keep the latest navigation target.
func _queue_page_scroll(offset: int) -> void:
	_pending_page_scroll = offset
	_restore_page_scroll.call_deferred()


func _restore_page_scroll() -> void:
	if _pending_page_scroll >= 0:
		_notice_scroll.scroll_vertical = _pending_page_scroll
		_pending_page_scroll = -1


func _choose_page(id: String) -> void:
	var changed := selected_page != id or _report_open() or _help_open
	if is_instance_valid(_players):
		_players.report_id = ""
	selected_page = id
	_help_open = false
	_refresh("page")
	if changed:
		_queue_page_scroll(0)
	retake_focus()


func _sync_heading() -> void:
	var report := _report_open()
	_back.visible = _help_open or report
	_notice_stack.visible = not _help_open and not report and selected_page == pages[0].id and _notice_stack.get_child_count() > 0
	_sync_places()
	var content: Control = _place_pages.get(selected_page)
	_notice_scroll.visible = _help_open or report or _notice_stack.visible or (is_instance_valid(content) and content.visible)
	heading.text = _builtin_pages.heading_title(report)


func _report_open() -> bool:
	return is_instance_valid(_players) and not _players.report_id.is_empty() and not _help_open


func _build_places() -> void:
	for registration in Places.ordered(places.pages):
		var id: String = registration.id
		var body := VBoxContainer.new()
		body.name = id
		body.hide()
		_page_stack.add_child(body)
		_place_pages[id] = body
		_build_place(body, registration)
		_builtin_pages.after_build(id)
	_builtin_pages.refresh_built_pages()
	for registration in Places.ordered(places.parts):
		var body: Control = _place_pages.get(registration.page)
		if body == null:
			continue
		if registration.has("player"):
			var player_row := VBoxContainer.new()
			player_row.name = registration.id
			body.add_child(player_row)
			if _build_place(player_row, registration) == null:
				player_row.queue_free()
			else:
				_player_parts[player_row] = registration.player
		else:
			_build_place(body, registration)


func _build_place(parent: Control, registration: Dictionary) -> Control:
	var build: Callable = registration.build
	if not build.is_valid():
		return null
	var control: Control = build.call()
	if control == null:
		return null
	control.name = registration.id
	parent.add_child(control)
	if control is BaseButton:
		_track_registered_button(control)
	for child in control.find_children("*", "BaseButton", true, false):
		_track_registered_button(child)
	return control


func _track_registered_button(button: BaseButton) -> void:
	button.pressed.connect(_record_registered_press.bind(button))


func _record_registered_press(button: BaseButton) -> void:
	if button == _native_press_target and not _native_press_id.is_empty():
		_accepted_presses[_native_press_id] = button


func _sync_places() -> void:
	var people: Dictionary = sections.values.get("players", {})
	var player_ids: Array[String] = []
	for person in people.get("people", []):
		player_ids.append(person.get("id", ""))
	for part in _player_parts:
		part.visible = _player_parts[part] in player_ids
	for id in _place_pages:
		var body: Control = _place_pages[id]
		body.visible = id == selected_page and not _help_open and not _report_open() and body.get_child_count() > 0
	if is_instance_valid(_players):
		_players.report_view.visible = _report_open()
	_help_page.visible = _help_open


## The parent is the available area. Layout in reference units, then multiply every measure.
## In particular the code stays square and the text is rasterized at its actual pixel size.
static func measures(available: Vector2) -> Dictionary:
	var u := minf(available.y / 1080.0, available.x / 1680.0)
	if u <= 0.0:
		return {}
	var width := available.x / u
	var height := available.y / u
	var side := minf(height - 48.0 - 78.0 - 14.0 - 10.0 - 46.0, width - 72.0 - 840.0)
	var right := minf(1200.0, width - 72.0 - side)
	var x := floorf((width - side - 24.0 - right) / 2.0)
	var y := floorf((height - (78.0 + 14.0 + side + 10.0 + 46.0)) / 2.0)
	return {"unit": u, "left": Rect2(x, y, side, 78.0 + 14.0 + side + 10.0 + 46.0),
		"panel": Rect2(x + side + 24.0, 24.0, right, height - 48.0)}


func _place(control: Control, rect: Rect2) -> void:
	control.position = rect.position * unit
	control.size = rect.size * unit


func _flat(role: String, radius: float = 0.0) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = colours[role]
	style.set_corner_radius_all(roundi(radius * unit))
	return style


func _font(label: Label, points: float, role: String, bold: bool = false) -> void:
	_localize_control(label)
	label.add_theme_font_size_override("font_size", maxi(1, roundi(points * unit)))
	label.add_theme_color_override("font_color", colours[role])
	label.add_theme_font_override("font", _bold_font if bold else get_theme_default_font())


func _resize_layout() -> void:
	if _opened and not _closed and _resize_scroll.is_empty():
		for area in [_rail_scroll, _notice_scroll, _dropdown_scroll]:
			if area.is_visible_in_tree():
				var bar: VScrollBar = area.get_v_scroll_bar()
				_resize_scroll[area] = bar.value / maxf(1.0, bar.max_value - bar.page)
	_layout()
	if not _resize_scroll.is_empty() and not get_tree().process_frame.is_connected(_restore_resize_scroll):
		get_tree().process_frame.connect(_restore_resize_scroll, CONNECT_ONE_SHOT)


func _restore_resize_scroll() -> void:
	if _opened and not _closed:
		var owner := get_viewport().gui_get_focus_owner()
		for area in _resize_scroll:
			if not area.is_visible_in_tree():
				continue
			var bar: VScrollBar = area.get_v_scroll_bar()
			if _can_focus(owner) and area.is_ancestor_of(owner):
				area.ensure_control_visible(owner)
			else:
				area.scroll_vertical = roundi(_resize_scroll[area] * maxf(0.0, bar.max_value - bar.page))
	_resize_scroll.clear()
	_schedule_tip_layout()


func _layout() -> void:
	var m := measures(size)
	if m.is_empty():
		return
	unit = m.unit
	var left_rect: Rect2 = m.left
	var panel_rect: Rect2 = m.panel
	var side := left_rect.size.x
	var right := panel_rect.size.x
	var height := panel_rect.size.y
	cover.size = size
	cover.color = colours.dim
	var selector_width := (side - 16.0) / 2.0
	var network_text := _selector_text_heights(network_selector, selector_width - 134)
	var way_text := _selector_text_heights(way_selector, selector_width - 134)
	var selector_height := maxf(78, maxf(network_text.x + network_text.y, way_text.x + way_text.y))
	var code_top := maxf(92, selector_height + 8)
	var address_height := _layout_address(side)
	var join_height := code_top + side + 10 + address_height
	# Keep the full address visible. If the extra lines exceed the available
	# height, the QR raster scales down inside the code panel.
	var code_height := side - maxf(0, join_height - height)
	join_height = code_top + code_height + 10 + address_height
	left_rect.position.y = floorf((size.y / unit - join_height) / 2)
	left_rect.size.y = join_height
	_place(left, left_rect)
	_layout_selector(network_selector, Rect2(0, 0, selector_width, selector_height), network_text)
	_layout_selector(way_selector, Rect2(selector_width + 16, 0, selector_width, selector_height), way_text)
	_place(code_panel, Rect2(0, code_top, side, code_height))
	_place(address_panel, Rect2(0, code_height + code_top + 10, side, address_height))
	_layout_code(side)
	_layout_copy_mark()
	_place(panel, panel_rect)
	panel.add_theme_stylebox_override("panel", _flat("ground", 18))
	_style_scroll(_rail_scroll)
	_place(_rail_scroll, Rect2(0, 0, 240, height))
	var rail_width := 240.0
	var rail_height := _layout_rail(rail_width)
	# A minimum height equal to the viewport can produce a spurious scrollbar
	# at fractional units due to roundoff. Expand to fill when all pages fit.
	rail.custom_minimum_size.y = 0.0
	if rail_height > height:
		rail_width -= _rail_scroll.get_v_scroll_bar().get_combined_minimum_size().x / unit
		rail.custom_minimum_size.y = _layout_rail(rail_width) * unit
	_place(page, Rect2(240, 0, right - 240, height))
	var page_style := _flat("surface", 18)
	page_style.corner_radius_top_left = 0
	page_style.corner_radius_bottom_left = 0
	page.add_theme_stylebox_override("panel", page_style)
	var content_width := right - 240.0 - 68.0
	_font(heading, 36, "text", true)
	var heading_offset := 54.0 if _back.visible else 0.0
	var heading_width := content_width - 70 - heading_offset
	var heading_height := maxf(54, _wrapped_height(heading, heading_width))
	_place(heading, Rect2(34 + heading_offset, 26, heading_width, heading_height))
	_place(_back, Rect2(34, 26, 44, 54))
	_style_action(_back, "icon", 28)
	var back_icon := _back.get_node_or_null("Icon") as TextureRect
	if back_icon != null:
		back_icon.modulate = colours.muted
		_place(back_icon, Rect2(5, 10, 34, 34))
	_place(close_button, Rect2(right - 240.0 - 34.0 - 54.0, 26, 54, 54))
	_style_action(close_button, "close", 28)
	close_button.tooltip_text = text("close")
	if _close_icon != null:
		_close_icon.modulate = colours.text
		_place(_close_icon, Rect2(13, 13, 28, 28))
	var body_top := 40 + heading_height
	_place(page_body, Rect2(34, body_top, content_width, height - body_top - 26))
	_builtin_pages.layout()
	_layout_list()
	_layout_tip()


func _layout_address(side: float) -> float:
	address_panel.add_theme_stylebox_override("panel", _flat("ground", 12))
	_font(_address, 24, "text", true)
	_style_action(_copy, "link", 24)
	_style_action(_help, "link", 24)
	var available := side - 40
	var line := TextLine.new()
	line.add_string(_address.text, _address.get_theme_font("font"), _address.get_theme_font_size("font_size"), _address.language)
	var address_width := minf(available, ceilf(line.get_line_width() / unit) + 1)
	var address_height := maxf(46, _wrapped_height(_address, address_width))
	_place(_address, Rect2(20, 0, address_width, address_height))
	var copy_width := maxf(28, _caption_width(text("copy"), 24) + 6) if _copy.visible else 0.0
	var help_width := _caption_width(text("help"), 24) + 8 if _help.visible else 0.0
	var copy_y := 0.0
	var copy_x := 20 + address_width + 16
	if _copy.visible and copy_x + copy_width > side - 20:
		copy_y = address_height
		copy_x = 20
	_place(_copy, Rect2(copy_x, copy_y, copy_width, 46))
	var help_y := copy_y
	var used_right := copy_x + copy_width if _copy.visible else 20 + address_width
	if _help.visible and used_right + 8 > side - 20 - help_width:
		help_y = address_height if copy_y == 0 else copy_y + 46
	_place(_help, Rect2(side - 20 - help_width, help_y, help_width, 46))
	var height := address_height
	if _copy.visible:
		height = maxf(height, copy_y + 46)
	if _help.visible:
		height = maxf(height, help_y + 46)
	return height


func _focus_style(radius: float) -> StyleBoxFlat:
	var style := _flat("focus", radius)
	style.draw_center = false
	style.border_color = colours.focus
	style.set_border_width_all(maxi(1, roundi(4 * unit)))
	return style


func _selector_text_heights(selector: Button, width: float) -> Vector2:
	var title := selector.get_node("Title") as Label
	var line := selector.get_node("Line") as Label
	_font(title, 28, "text", true)
	_font(line, 24, line.get_meta("role", "muted"))
	if selector.get_meta("empty", false):
		title.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		return Vector2(_wrapped_height(title, width), 0)
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return Vector2(maxf(36, title.get_minimum_size().y / unit),
		maxf(30, line.get_minimum_size().y / unit) if not line.text.is_empty() else 0)


func _layout_selector(selector: Button, rect: Rect2, text_heights: Vector2) -> void:
	_place(selector, rect)
	var expanded := (selector == network_selector and _list_section == "networks") \
		or (selector == way_selector and _list_section == "ways")
	var style := _flat("surface", 16 if expanded else 12)
	if expanded:
		style.border_color = colours.focus
		style.set_border_width_all(maxi(1, roundi(4 * unit)))
		style.set_expand_margin_all(4 * unit)
	for state in ["normal", "hover", "pressed"]:
		selector.add_theme_stylebox_override(state, style)
	selector.add_theme_stylebox_override("focus", _focus_style(12))
	var icon := selector.get_node("Icon") as TextureRect
	var arrow := selector.get_node("Arrow") as TextureRect
	var title := selector.get_node("Title") as Label
	var line := selector.get_node("Line") as Label
	icon.modulate = colours.muted
	arrow.modulate = colours.muted
	_place(icon, Rect2(20, (rect.size.y - 36) / 2, 36, 36))
	_place(arrow, Rect2(rect.size.x - 46, (rect.size.y - 26) / 2, 26, 26))
	var text_width := rect.size.x - 134
	var top := maxf(0, (rect.size.y - text_heights.x - text_heights.y) / 2)
	_place(title, Rect2(72, top, text_width, text_heights.x))
	_place(line, Rect2(72, top + text_heights.x, text_width, text_heights.y))


func _layout_rail(width: float) -> float:
	var top := 0.0
	for index in pages.size():
		var info: Dictionary = pages[index]
		var entry: Button = _rail_entries[info.id]
		var chosen: bool = info.id == selected_page
		var style := _flat("surface" if chosen else "ground")
		if index == 0:
			style.corner_radius_top_left = roundi(18 * unit)
		for state in ["normal", "hover", "pressed"]:
			entry.add_theme_stylebox_override(state, style)
		entry.add_theme_stylebox_override("focus", _focus_style(0))
		var mark := entry.get_node("Mark") as RailMark
		mark.colour = colours.mark
		mark.radius = float(roundi(18 * unit)) if index == 0 else 0.0
		mark.visible = chosen
		var icon := entry.get_node("Icon") as TextureRect
		icon.modulate = colours.warn if info.warn else colours.text if chosen else colours.muted
		_place(icon, Rect2(24, 20, 36, 36))
		var title := entry.get_node("Title") as Label
		var value := entry.get_node("Value") as Label
		_font(title, 26, "text" if chosen else "muted", chosen)
		_font(value, 24, "warn" if info.warn else "muted")
		value.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		var title_height := maxf(32, title.get_minimum_size().y / unit)
		var value_height := _wrapped_height(value, width - 38)
		var entry_height := maxf(150, 66 + title_height + value_height)
		_place(entry, Rect2(0, top, width, entry_height))
		_place(mark, Rect2(0, 0, 7, entry_height))
		mark.queue_redraw()
		_place(title, Rect2(24, 62, width - 38, title_height))
		_place(value, Rect2(24, 62 + title_height, width - 38, value_height))
		top += entry_height
	return top


func _wrap_label(parent: Control, node_name: String) -> Label:
	var label := _add_label(parent, node_name)
	label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return label


func _accessible(control: Control, caption: String) -> void:
	if "accessibility_name" in control:
		control.set("accessibility_name", caption)


func _action_button(parent: Control, node_name: String, role: String, caption: String,
		handler: Callable) -> Control:
	var maker: Callable = options.get("make_button", Callable())
	var made: Variant = maker.call(role, caption) if maker.is_valid() else null
	var part := ButtonPart.new(made, caption)
	var control := part.control
	control.name = node_name
	control.set_meta("button_part", part)
	if part.builtin:
		_connect_sound(control as BaseButton)
	control.set_meta("button_role", role)
	control.set_meta("button_caption", caption)
	parent.add_child(control)
	part.connect_pressed(_activate_action.bind(handler, control))
	_localize_control(control)
	part.set_state(false, false, caption)
	part.state_changed.connect(retake_focus)
	_accessible(control, caption)
	return control


func _wire_button(button: BaseButton, handler: Callable) -> void:
	var part := ButtonPart.new(button, "")
	button.set_meta("button_part", part)
	part.connect_pressed(_activate_action.bind(handler, button))
	_connect_sound(button)


# A button supplied by the mod makes its own sounds.
func _connect_sound(button: BaseButton) -> void:
	button.mouse_entered.connect(func() -> void:
		if _pointer and not button.disabled:
			_play_sound("hover"))
	button.focus_entered.connect(func() -> void:
		if not _pointer:
			_play_sound("hover"))
	button.set_meta("sounds", true)


func _play_sound(kind: String) -> void:
	var player: Callable = options.get("play_sound", Callable())
	if player.is_valid() and _sounding and not _closed:
		player.call(kind)


func _activate_action(handler: Callable, control: Control) -> bool:
	if not _opened or _closed or control == _native_release_target or control not in _focus_order():
		return false
	_last_activation_frame = Engine.get_process_frames()
	var previous_input := _closing_input
	if control == _native_press_target and _down.has(_native_press_id):
		_closing_input = _native_press_id
	if control.has_meta("sounds"):
		_play_sound("press")
	handler.call()
	_closing_input = previous_input
	return true


func _button_part(control: Control) -> ButtonPart:
	return control.get_meta("button_part") as ButtonPart


func _style_action(control: Control, role: String, points: float) -> void:
	_localize_control(control)
	if not _button_part(control).builtin:
		return
	var button := control as Button
	var back := "accent" if role == "main" else "raised"
	var front := "on-accent" if role == "main" else "link" if role == "link" else "text"
	button.add_theme_font_override("font", _bold_font if role == "main" else get_theme_default_font())
	button.add_theme_font_size_override("font_size", maxi(1, roundi(points * unit)))
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		button.add_theme_color_override(state, colours[front])
	for state in ["normal", "hover", "pressed"]:
		var transparent: bool = role == "link" or (role == "icon" and state == "normal")
		var style: StyleBox = StyleBoxEmpty.new() if transparent else _flat(back, 10)
		button.add_theme_stylebox_override(state, style)
	var focus := _focus_style(10)
	if role == "icon":
		focus.draw_center = true
		focus.bg_color = colours.raised
	button.add_theme_stylebox_override("focus", focus)


func _caption_width(caption: String, points: float) -> float:
	var line := TextLine.new()
	line.add_string(caption, get_theme_default_font(), maxi(1, roundi(points * unit)), _catalogue.tag)
	return line.get_line_width() / unit


func _on_list_cover_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and not event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		_dropdown_cover.accept_event()
		_close_list()


func _open_list(section: String) -> void:
	if _list_section == section:
		_close_list()
		return
	_close_list()
	var data := _join_data(section)
	var entries: Array = data.entries
	if entries.is_empty():
		return
	_hide_tip()
	_list_section = section
	for value in entries:
		var entry: Dictionary = value
		var row := Button.new()
		row.name = "Entry%d" % _list_entries.size()
		row.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		row.set_meta("entry", entry)
		_dropdown_rows.add_child(row)
		_list_entries.append(row)
		var title: String = entry.get("title", "")
		var line: String = entry.get("line", "")
		var icon: String = entry.get("icon", "link")
		var tip: String = entry.get("reason", "")
		if section == "networks":
			icon = NETWORK_ICONS.get(entry.get("kind", "other"), "net")
			tip = _network_tip(entry)
			if entry.get("recommended", false):
				line = text("network.recommended", {"line": line})
		_add_icon(row, "Icon", icon)
		_wrap_label(row, "Title").text = title
		_wrap_label(row, "Line").text = line
		_accessible(row, title + "\n" + line)
		_set_tip(row, title, tip)
		_wire_button(row, _choose_entry.bind(section, entry))
		if data.get("chosen", "") == entry.get("id", ""):
			_add_icon(row, "Chosen", "ok")
		var setup_value: Variant = entry.get("setup")
		if section == "ways" and setup_value is Dictionary:
			_action_button(row, "Setup", "quiet", setup_value.get("text", ""),
				_setup_way.bind(entry.get("id", "")))
	_dropdown_cover.show()
	_dropdown.show()
	_dropdown_scroll.scroll_vertical = 0
	_layout()
	_focus_start()


func _refresh_list_texts() -> void:
	if _list_section != "networks":
		return
	for row in _list_entries:
		var entry: Dictionary = row.get_meta("entry")
		var title: String = entry.get("title", "")
		var line: String = entry.get("line", "")
		if entry.get("recommended", false):
			line = text("network.recommended", {"line": line})
		(row.get_node("Line") as Label).text = line
		_accessible(row, title + "\n" + line)
		_set_tip(row, title, _network_tip(entry))


func _close_list() -> void:
	if _list_section.is_empty():
		return
	_hide_tip()
	var selector := network_selector if _list_section == "networks" else way_selector
	_list_section = ""
	_dropdown.hide()
	_dropdown_cover.hide()
	for row in _list_entries:
		_dropdown_rows.remove_child(row)
		row.queue_free()
	_list_entries.clear()
	for button in [network_selector, way_selector]:
		var rect := Rect2(button.position / unit, button.size / unit)
		_layout_selector(button, rect, _selector_text_heights(button, rect.size.x - 134))
	if _opened and not _closed:
		_focus_target(selector)


func _choose_entry(section: String, entry: Dictionary) -> void:
	if section != _list_section or (section == "ways" and not entry.get("enabled", false)):
		return
	_close_list()
	command.emit("choose_network" if section == "networks" else "choose_way", {"id": entry.get("id", "")})


func _setup_way(id: String) -> void:
	_close_list()
	command.emit("setup_way", {"id": id})


func _style_scroll(scroll_area: ScrollContainer) -> void:
	scroll_area.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var scrollbar := scroll_area.get_v_scroll_bar()
	var track := _flat("ground", 6)
	track.content_margin_left = 6 * unit
	track.content_margin_right = 6 * unit
	scrollbar.add_theme_stylebox_override("scroll", track)
	var grabber := _flat("muted", 6)
	grabber.content_margin_top = 8 * unit
	grabber.content_margin_bottom = 8 * unit
	for state in ["grabber", "grabber_highlight", "grabber_pressed"]:
		scrollbar.add_theme_stylebox_override(state, grabber)


func _layout_list() -> void:
	if _list_section.is_empty():
		return
	_style_scroll(_dropdown_scroll)
	_dropdown_cover.size = size
	var networks := _list_section == "networks"
	var width := minf(left.size.x / unit, 600.0 if networks else 560.0)
	var list_x := left.position.x / unit if networks else (left.position.x + left.size.x) / unit - width
	var list_y := left.position.y / unit + 92
	var max_height := size.y / unit - list_y - 24
	# Reserve space for the scroll bar only if the full list will not fit.
	var total := _layout_list_rows(width - 24)
	var height := minf(total + 24, max_height)
	if total + 24 > max_height:
		var scrollbar_width := _dropdown_scroll.get_v_scroll_bar().get_combined_minimum_size().x / unit
		total = _layout_list_rows(width - 30 - scrollbar_width)
	_place(_dropdown, Rect2(list_x, list_y, width, height))
	var style := _flat("surface", 12)
	style.shadow_color = Color(0, 0, 0, 0.65)
	style.shadow_size = roundi(14 * unit)
	style.shadow_offset = Vector2(0, 7) * unit
	_dropdown.add_theme_stylebox_override("panel", style)
	_place(_dropdown_scroll, Rect2(12, 12, width - 24, height - 24))
	_dropdown_rows.custom_minimum_size = Vector2(0, total * unit)


func _layout_list_rows(width: float) -> float:
	var y := 0.0
	for row in _list_entries:
		var entry: Dictionary = row.get_meta("entry")
		var title := row.get_node("Title") as Label
		var line := row.get_node("Line") as Label
		var icon := row.get_node("Icon") as TextureRect
		var chosen := row.get_node_or_null("Chosen") as TextureRect
		var setup := row.get_node_or_null("Setup") as Control
		var enabled: bool = _list_section == "networks" or entry.get("enabled", false)
		var role := "text" if enabled else "muted"
		var line_role := "warn" if not entry.get("warning", "").is_empty() else "muted"
		var background := "raised" if chosen != null else "surface"
		for state in ["normal", "hover", "pressed"]:
			row.add_theme_stylebox_override(state, _flat(background if state == "normal" else "raised", 10))
		row.add_theme_stylebox_override("focus", _focus_style(10))
		icon.modulate = colours.muted
		var right := 14.0
		if setup != null:
			_style_action(setup, "link", 24)
			right += minf(width * 0.30, _caption_width(setup.get_meta("button_caption"), 24) + 12)
		if chosen != null:
			right += 46
		var text_width := width - 66 - right
		_font(title, 28, role, true)
		_font(line, 24, line_role)
		var title_height := _wrapped_height(title, text_width)
		var line_height := _wrapped_height(line, text_width)
		var height := maxf(82, title_height + line_height + 20)
		_place(row, Rect2(0, y, width, height))
		_place(icon, Rect2(14, (height - 36) / 2, 36, 36))
		var top := (height - title_height - line_height) / 2
		_place(title, Rect2(66, top, text_width, title_height))
		_place(line, Rect2(66, top + title_height, text_width, line_height))
		if setup != null:
			var setup_width := minf(width * 0.30, _caption_width(setup.get_meta("button_caption"), 24) + 12)
			_place(setup, Rect2(width - 14 - setup_width, (height - 44) / 2, setup_width, 44))
		if chosen != null:
			chosen.modulate = colours.good
			_place(chosen, Rect2(width - right + 10, (height - 30) / 2, 30, 30))
		y += height
	return y


func _wrapped_height(label: Label, width: float) -> float:
	label.size.x = maxf(1, width * unit)
	return maxf(label.get_minimum_size().y / unit, label.get_theme_font_size("font_size") / unit)


func _network_tip(entry: Dictionary) -> String:
	var warning: String = entry.get("warning", "")
	if not warning.is_empty():
		return warning
	if entry.is_empty():
		return ""
	var tip: String = entry.get("tip", "")
	if not tip.is_empty():
		return tip
	var key: String = {"ethernet": "network.tip.ethernet", "wifi": "network.tip.wifi",
		"vpn": "network.tip.vpn", "name": "network.tip.name", "fixed": "network.tip.fixed",
		"internet": "network.tip.internet"}.get(entry.get("kind"), "network.tip.unknown")
	return text(key)


func _refresh_code() -> void:
	var code: Dictionary = sections.values.get("code", {})
	var address: String = code.get("address", "")
	var payload: String = code.get("copy", "")
	var restore_copy_focus := false
	if address != _address.text or payload != _copy_payload:
		_copy_timer.stop()
		_copy_result = ""
		# Keep ordinary refreshes on the same control. A pending press cannot
		# copy the newly supplied payload, even if the link is still visible.
		if not _held_mouse.is_empty() or (_copy.has_focus() and not _down.is_empty()):
			restore_copy_focus = _copy.has_focus()
			var index := _copy.get_index()
			address_panel.remove_child(_copy)
			_copy.queue_free()
			_copy = _action_button(address_panel, "Copy", "quiet", text("copy"), _request_copy)
			address_panel.move_child(_copy, index)
	_address.text = address
	_copy_payload = payload
	_copy.visible = not address.is_empty() and not payload.is_empty()
	_set_copy_state()
	_set_tip(_copy, text("copy"), text("copy.tip"))
	if restore_copy_focus and _copy.visible:
		_focus_target(_copy)
	var rows: Array = code.get("rows", [])
	if rows != _code_rows:
		_code_rows = rows.duplicate()
		_qr.texture = _qr_texture(rows)
	_qr.visible = _qr.texture != null
	code_panel.color = Color.WHITE if _qr.visible else colours.surface
	_code_title.text = code.get("title", "")
	_code_message.text = code.get("message", "")
	_code_text.text = code.get("text", "")
	if not _qr.visible and _code_title.text.is_empty() and _code_message.text.is_empty() and _code_text.text.is_empty():
		if _chosen("networks").is_empty():
			_code_message.text = text("network.no_code")
	for label in [_code_title, _code_message, _code_text]:
		label.visible = not _qr.visible and not label.text.is_empty()
	var action: Variant = code.get("action")
	if action != _last_code_action:
		if is_instance_valid(_code_action):
			code_panel.remove_child(_code_action)
			_code_action.queue_free()
			_code_action = null
		if action is Dictionary:
			_code_action = _action_button(code_panel, "Action", "main", action.get("text", ""),
				_emit_code_action.bind(action.get("id", "")))
	if is_instance_valid(_code_action):
		_code_action.visible = not _qr.visible
	_last_code_action = action
	_code_play_icon.visible = CouchPlay.first_mode(sections.values.get("couch_play", {})) and not _qr.visible
	_help.visible = not _code_play_icon.visible


static func _qr_texture(rows: Array) -> Texture2D:
	var count := rows.size()
	if count == 0:
		return null
	# The texture holds one pixel per module including the four-module quiet zone.
	for row in rows:
		if row.length() != count:
			return null
		for column in count:
			if row[column] not in ["0", "1"]:
				return null
	var image := Image.create(count + 8, count + 8, false, Image.FORMAT_RGB8)
	image.fill(Color.WHITE)
	for y in count:
		for x in count:
			if rows[y][x] == "1":
				image.set_pixel(x + 4, y + 4, Color.BLACK)
	return ImageTexture.create_from_image(image)


func _relayout_code() -> void:
	if is_instance_valid(_qr) and _qr.texture != null:
		_layout_code(code_panel.size.x / unit)


func _layout_code(side: float) -> void:
	if _qr.texture != null:
		var modules := _qr.texture.get_width()
		# Canvas-items stretching changes the number of screen pixels in a local unit.
		var transform := get_viewport().get_final_transform() * code_panel.get_global_transform_with_canvas()
		var bounds := transform * Rect2(Vector2.ZERO, code_panel.size)
		var inner_start := bounds.position.ceil()
		var inner_size := bounds.end.floor() - inner_start
		var pixels := floori(minf(inner_size.x, inner_size.y) / modules)
		_qr.visible = pixels > 0
		if pixels > 0:
			var span := Vector2.ONE * float(pixels * modules)
			var origin := inner_start + ((inner_size - span) / 2).floor()
			var local_rect := transform.affine_inverse() * Rect2(origin, span)
			_qr.position = local_rect.position
			_qr.size = local_rect.size
		return
	var width := side - 80
	var height := 148.0 if _code_play_icon.visible else 0.0
	for label in [_code_title, _code_message, _code_text]:
		if label.visible:
			_font(label, 36 if label == _code_title else 28,
				"muted" if _code_play_icon.visible and label != _code_title else "text", label == _code_title)
			label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			height += _wrapped_height(label, width) + 14
	if is_instance_valid(_code_action) and _code_action.visible:
		height += 66
	var y := maxf(0, (code_panel.size.y / unit - height) / 2)
	if _code_play_icon.visible:
		_code_play_icon.modulate = colours.muted
		_place(_code_play_icon, Rect2((side - 120) / 2, y, 120, 120))
		y += 148
	for label in [_code_title, _code_message, _code_text]:
		if label.visible:
			var label_height := _wrapped_height(label, width)
			_place(label, Rect2(40, y, width, label_height))
			y += label_height + 14
	if is_instance_valid(_code_action) and _code_action.visible:
		_style_action(_code_action, "main", 28)
		var action_width := minf(width, _caption_width(_code_action.get_meta("button_caption"), 28) + 44)
		_place(_code_action, Rect2((side - action_width) / 2, y, action_width, 54))


func _emit_code_action(id: String) -> void:
	command.emit("code_action", {"id": id})


func _request_copy() -> void:
	if not _copy_payload.is_empty() and _copy.visible:
		_copy_requests.append({"address": _address.text, "text": _copy_payload})
		command.emit("copy", {"text": _copy_payload})


func _request_report_copy(id: String, opening: int) -> void:
	_copy_requests.append({"report_opening": opening})
	command.emit("copy_report", {"id": id})


func copied(ok: bool) -> void:
	if _closed:
		return
	if not _copy_requests.is_empty():
		var request: Dictionary = _copy_requests.pop_front()
		if request.has("report_opening"):
			if _report_open() and _players.report_opening == request.report_opening:
				_players.copy_feedback(ok)
			return
		if request.address != _address.text or request.text != _copy_payload or not _copy.visible:
			return
	_copy_result = "ok" if ok else "x"
	_set_copy_state()
	_copy_timer.start()


func _clear_copy_feedback() -> void:
	_copy_result = ""
	_set_copy_state()


func _set_copy_state() -> void:
	var caption := text("copy")
	_copy.set_meta("button_caption", caption)
	var feedback := not _copy_result.is_empty()
	_button_part(_copy).set_state(false, false, "" if feedback else caption)
	_accessible(_copy, text("copied.ok" if _copy_result == "ok" else "copied.x") if feedback else caption)
	var mark := _copy.get_node_or_null("Result") as TextureRect
	if mark == null:
		mark = _add_icon(_copy, "Result", "")
	mark.visible = feedback
	mark.texture = icon_texture(_copy_result)
	mark.modulate = colours.good if _copy_result == "ok" else colours.danger
	_layout_copy_mark()


func _layout_copy_mark() -> void:
	var mark := _copy.get_node_or_null("Result") as TextureRect
	if mark != null:
		_place(mark, Rect2((_copy.size / unit - Vector2(28, 28)) / 2, Vector2(28, 28)))


func _back_from_subpage() -> void:
	if _help_open:
		_hide_help()
	elif _report_open():
		_players.hide_report()


func _show_help() -> void:
	_help_page.open_subpage()


func _hide_help() -> void:
	_help_page.close_subpage()


func _set_tip(owner: Control, title: String, description: String) -> void:
	if not owner.has_meta("tip"):
		owner.mouse_entered.connect(_tip_mouse_entered.bind(owner))
		owner.focus_entered.connect(_show_tip.bind(owner))
		owner.mouse_exited.connect(_tip_mouse_exited.bind(owner))
		owner.focus_exited.connect(_hide_owner_tip.bind(owner))
		owner.tree_exiting.connect(_tip_mouse_exited.bind(owner))
	var tip := {"title": title, "text": description}
	var previous: Dictionary = owner.get_meta("tip", {})
	var changed: bool = previous != tip
	owner.set_meta("tip", tip)
	if _tip_owner == owner and changed:
		if description.is_empty() and not is_instance_valid(_tip):
			# A supplied kit owns its current tip until the owner loses hover or focus.
			return
		_hide_tip()
		_show_tip(owner)
	elif changed and previous.get("text", "").is_empty() and _tip_owner == null \
			and (owner.has_focus() or _hovered_tip_owner == owner):
		_show_tip(owner)


func _tip_mouse_entered(owner: Control) -> void:
	_hovered_tip_owner = owner
	_show_tip(owner)


func _tip_mouse_exited(owner: Control) -> void:
	if _hovered_tip_owner == owner:
		_hovered_tip_owner = null
	_hide_owner_tip(owner)


func _show_tip(owner: Control) -> void:
	if not owner.is_visible_in_tree() or (not _list_section.is_empty() and owner in [network_selector, way_selector]):
		return
	var tip: Dictionary = owner.get_meta("tip")
	if tip.text.is_empty() or _tip_owner == owner:
		return
	_hide_tip()
	var supplied: Callable = options.get("show_tip", Callable())
	_tip_owner = owner
	if supplied.is_valid():
		supplied.call(owner, tip.title, tip.text)
		return
	_tip = _add_panel(self, "Tip")
	_tip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tip.clip_contents = true
	_tip_title = _wrap_label(_tip, "Title")
	_tip_title.text = tip.title
	_tip_text = _wrap_label(_tip, "Text")
	_tip_text.text = tip.text
	_layout_tip()


func _hide_owner_tip(owner: Control) -> void:
	if _tip_owner == owner:
		_hide_tip()


func _hide_tip() -> void:
	if is_instance_valid(_tip):
		remove_child(_tip)
		_tip.queue_free()
	_tip = null
	_tip_owner = null


func _layout_tip() -> void:
	if not is_instance_valid(_tip) or not is_instance_valid(_tip_owner):
		return
	var style := _flat("raised", 12)
	style.shadow_color = Color(0, 0, 0, 0.5)
	style.shadow_size = roundi(8 * unit)
	_tip.add_theme_stylebox_override("panel", style)
	var width := minf(520, size.x / unit - 24)
	_font(_tip_title, 26, "text", true)
	_font(_tip_text, 24, "text")
	var title_height := _wrapped_height(_tip_title, width - 32)
	var text_height := _wrapped_height(_tip_text, width - 32)
	var height := minf(title_height + text_height + 40, size.y / unit)
	var around := _tip_owner.get_global_rect()
	var visible_part := around
	var node := _tip_owner.get_parent()
	while node != null and node != self:
		if node is ScrollContainer:
			visible_part = visible_part.intersection((node as Control).get_global_rect())
		node = node.get_parent()
	_tip.visible = _tip_owner.is_visible_in_tree() and visible_part.has_area()
	if not _tip.visible:
		return
	var origin := around.end - global_position
	origin.x = around.position.x - global_position.x
	if origin.y + height * unit > size.y:
		origin.y = around.position.y - global_position.y - height * unit
	origin.x = clampf(origin.x, 0, maxf(0, size.x - width * unit))
	origin.y = clampf(origin.y, 0, maxf(0, size.y - height * unit))
	_place(_tip, Rect2(origin / unit, Vector2(width, height)))
	_place(_tip_title, Rect2(16, 16, width - 32, title_height))
	_place(_tip_text, Rect2(16, title_height + 24, width - 32, text_height))


func _scroll_changed(_value: float) -> void:
	_schedule_tip_layout()


func _schedule_tip_layout() -> void:
	if is_instance_valid(_tip) and not get_tree().process_frame.is_connected(_layout_tip):
		get_tree().process_frame.connect(_layout_tip, CONNECT_ONE_SHOT)


# Input and focus belong to this instance, including the short wait after close.
func _input(event: InputEvent) -> void:
	var id := _input_id(event)
	if _closed:
		if not id.is_empty() and id == _waiting_release:
			get_viewport().set_input_as_handled()
			if not event.is_pressed():
				_waiting_release = ""
				queue_free()
		return
	if not _opened or not is_visible_in_tree():
		return
	_clear_native_dispatch()
	if event is InputEventMouseButton:
		if event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE,
				MOUSE_BUTTON_XBUTTON1, MOUSE_BUTTON_XBUTTON2]:
			if event.pressed:
				_held_mouse[event.button_index] = true
			else:
				_held_mouse.erase(event.button_index)
				_defer_retake()
	if not id.is_empty():
		if event.is_pressed():
			if not event.is_echo():
				_down.erase(id)
				_down[id] = event.is_action("ui_accept", true)
				if id == _cancelled_input:
					_cancelled_input = ""
				_accepted_presses.erase(id)
				# A supplied Control can use any key or pad binding during GUI dispatch.
				_native_press_id = id
				_native_press_target = get_viewport().gui_get_focus_owner()
				_clear_native_dispatch.call_deferred()
		else:
			_down.erase(id)
			if id == _cancelled_input:
				_cancelled_input = ""
			var accepted: Variant = _accepted_presses.get(id)
			_accepted_presses.erase(id)
			if id in _used:
				_used.erase(id)
				get_viewport().set_input_as_handled()
			elif is_instance_valid(accepted):
				_native_release_target = accepted
				_clear_native_dispatch.call_deferred()
			return
	var mouse := event is InputEventMouseMotion or event is InputEventMouseButton
	if not options.own_input:
		if mouse and _walked_from_pointer:
			set_pointer(true)
		return
	if mouse:
		set_pointer(true)
		return
	var operation := _input_operation(event)
	if event is InputEventJoypadMotion:
		var axis := Vector2i(event.device, event.axis)
		var direction := int(signf(event.axis_value)) if operation.is_valid() else 0
		var previous_direction: int = _axis_directions.get(axis, 0)
		if direction != 0:
			_axis_directions[axis] = direction
		else:
			_axis_directions.erase(axis)
		if direction != 0 or previous_direction != 0:
			get_viewport().set_input_as_handled()
		if direction == 0 or direction == previous_direction:
			return
	elif not event.is_pressed():
		return
	if not operation.is_valid():
		return
	# A repeat from before this opening belongs to the earlier screen.
	if event.is_echo() and id not in _down:
		return
	_clear_native_dispatch()
	get_viewport().set_input_as_handled()
	if not id.is_empty() and id not in _used:
		_used.append(id)
	set_pointer(false)
	if not event.is_echo() or operation.get_method() not in [&"accept", &"cancel"]:
		_dispatch_input = id
		operation.call()
		_dispatch_input = null


func _input_operation(event: InputEvent) -> Callable:
	if event is InputEventJoypadButton:
		match event.button_index:
			JOY_BUTTON_A: return accept
			JOY_BUTTON_B, JOY_BUTTON_START: return cancel
			JOY_BUTTON_DPAD_UP: return move.bind(Vector2.UP)
			JOY_BUTTON_DPAD_DOWN: return move.bind(Vector2.DOWN)
			JOY_BUTTON_DPAD_LEFT: return move.bind(Vector2.LEFT)
			JOY_BUTTON_DPAD_RIGHT: return move.bind(Vector2.RIGHT)
			JOY_BUTTON_LEFT_SHOULDER: return scroll.bind(-1)
			JOY_BUTTON_RIGHT_SHOULDER: return scroll.bind(1)
	if event.is_action_pressed("ui_cancel", true, true):
		return cancel
	if event.is_action_pressed("ui_accept", true, true):
		return accept
	if event.is_action_pressed("ui_focus_prev", true, true):
		return previous
	if event.is_action_pressed("ui_focus_next", true, true):
		return next
	if event.is_action_pressed("ui_page_up", true, true):
		return scroll.bind(-1)
	if event.is_action_pressed("ui_page_down", true, true):
		return scroll.bind(1)
	var directions := {"ui_up": Vector2.UP, "ui_down": Vector2.DOWN, "ui_left": Vector2.LEFT, "ui_right": Vector2.RIGHT}
	for action in directions:
		if event.is_action_pressed(action, true, true):
			return move.bind(directions[action])
	return Callable()


static func _input_id(event: InputEvent) -> String:
	if event is InputEventKey:
		return "key:%s" % (event.physical_keycode if event.physical_keycode != 0 else event.keycode)
	if event is InputEventJoypadButton:
		return "pad:%s:%s" % [event.device, event.button_index]
	return ""


func _clear_native_dispatch() -> void:
	_native_press_id = ""
	_native_press_target = null
	_native_release_target = null


func _window_focus_lost() -> void:
	_down.clear()
	_used.clear()
	_accepted_presses.clear()
	_cancelled_input = ""
	_axis_directions.clear()
	_held_mouse.clear()
	_clear_native_dispatch()
	_defer_retake()
	if _closed:
		queue_free()


func _on_cover_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and not event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		cover.accept_event()
		close()


func cancel() -> void:
	if not _opened or _closed:
		return
	var input := _operation_input_id()
	if not input.is_empty():
		if input == _cancelled_input:
			return
		_cancelled_input = input
	if not _list_section.is_empty():
		_close_list()
	elif _help_open or _report_open():
		_back_from_subpage()
	elif is_instance_valid(_mods) and _mods.cancel_question():
		return
	else:
		_closing_input = input
		close()


func _operation_input_id() -> String:
	if _dispatch_input != null:
		return _dispatch_input
	return _down.keys().back() if not _down.is_empty() else ""


func accept() -> void:
	if not _opened or _closed or _last_activation_frame == Engine.get_process_frames():
		return
	var target := get_viewport().gui_get_focus_owner()
	# A mod may forward the native accept during _input, before GUI dispatch.
	if target == _native_press_target and not _native_press_id.is_empty():
		get_viewport().set_input_as_handled()
		# A registered press-mode button may already have fired during GUI dispatch.
		if _accepted_presses.has(_native_press_id) and _accepted_presses[_native_press_id] == target:
			return
	if target not in _focus_order():
		retake_focus()
		return
	_closing_input = _operation_input_id()
	if _down.has(_closing_input):
		_accepted_presses[_closing_input] = target
	# A consuming hotkey can deliver accept after BaseButton has begun its native
	# ui_accept press. Clear that pending release before activating it ourselves.
	if not options.own_input and target is BaseButton and _down.get(_closing_input, false):
		target.release_focus()
		target.grab_focus()
	if target is BaseButton and (target as BaseButton).toggle_mode:
		var button := target as BaseButton
		if not button.button_pressed or button.button_group == null or button.button_group.allow_unpress:
			button.button_pressed = not button.button_pressed
		_last_activation_frame = Engine.get_process_frames()
		button.pressed.emit()
	elif target.has_meta("button_part"):
		_button_part(target).activate()
	elif target is BaseButton:
		_last_activation_frame = Engine.get_process_frames()
		(target as BaseButton).pressed.emit()
	_closing_input = ""


func next() -> void:
	_walk(1)


func previous() -> void:
	_walk(-1)


func _walk(amount: int) -> void:
	if _pointer:
		set_pointer(false)
		_walked_from_pointer = true
	_step_focus(_focus_order(), amount)


func move(direction: Vector2) -> void:
	if not _opened or _closed or direction == Vector2.ZERO:
		return
	retake_focus()
	var target := get_viewport().gui_get_focus_owner()
	var groups := _focus_groups()
	_focus_target(_direction_target(target, direction, groups))


func _direction_target(target: Control, direction: Vector2, groups: Array) -> Control:
	for index in groups.size():
		var group: Array[Control] = groups[index]
		var at := group.find(target)
		if at == -1:
			continue
		if absf(direction.y) >= absf(direction.x):
			return group[posmod(at + int(signf(direction.y)), group.size())]
		var other := index + int(signf(direction.x))
		if other >= 0 and other < groups.size() and not groups[other].is_empty():
			var selected: Control = _rail_entries.get(selected_page)
			return selected if other == 1 and selected in groups[other] else groups[other][0]
	return target


func _focus_groups() -> Array:
	if not _list_section.is_empty():
		return [_focusables(_dropdown_rows)]
	return [_left_order(), _rail_order(), _page_order()]


func scroll(pages_to_scroll: int) -> void:
	if not _opened or _closed:
		return
	if _list_section.is_empty() and _report_open() and get_viewport().gui_get_focus_owner() in _page_order():
		_players.scroll_report(pages_to_scroll)
		return
	var area: ScrollContainer = _dropdown_scroll if not _list_section.is_empty() else null
	var node: Node = get_viewport().gui_get_focus_owner()
	while area == null and is_instance_valid(node) and node != self:
		if node is ScrollContainer:
			area = node
			break
		node = node.get_parent()
	if area == null and _notice_scroll.is_visible_in_tree() and get_viewport().gui_get_focus_owner() in _page_order():
		area = _notice_scroll
	if area != null:
		_reveal_retries = 0
		if get_tree().process_frame.is_connected(_reveal_current_focus):
			get_tree().process_frame.disconnect(_reveal_current_focus)
		var step := roundi(area.get_v_scroll_bar().page) * pages_to_scroll
		if area == _notice_scroll and _pending_page_scroll >= 0:
			_pending_page_scroll = maxi(0, _pending_page_scroll + step)
			area.scroll_vertical = _pending_page_scroll
		else:
			area.scroll_vertical += step


func set_pointer(enabled: bool) -> void:
	_walked_from_pointer = false
	if _pointer == enabled:
		return
	_pointer = enabled
	if _opened and not _closed:
		if enabled:
			retake_focus()
		else:
			_focus_start()


func retake_focus() -> void:
	if not _opened or _closed or not is_visible_in_tree():
		return
	var order := _focus_order()
	_sync_focus_paths(order)
	var owner := get_viewport().gui_get_focus_owner()
	if _pointer:
		# Keep selected report text available for native copy shortcuts.
		if owner is TextEdit and owner in order and owner.get_meta("keep_pointer_selection", false) and owner.has_selection():
			return
		if _held_mouse.is_empty() or owner not in order:
			grab_focus()
		return
	if owner in order:
		_last_focus = owner
		_last_order = order
		return
	if is_instance_valid(_last_focus) and _last_focus in order:
		_focus_target(_last_focus)
		return
	var old_index := _last_order.find(_last_focus)
	if old_index != -1:
		for offset in range(1, _last_order.size()):
			var candidate := _last_order[(old_index + offset) % _last_order.size()]
			if is_instance_valid(candidate) and candidate in order:
				_focus_target(candidate)
				return
	_focus_start()


func _focus_start() -> void:
	if not _opened or _closed:
		return
	var order := _focus_order()
	if not _list_section.is_empty():
		for row in _list_entries:
			if row.has_node("Chosen"):
				_focus_target(row)
				return
	elif options.focus == "way" and way_selector in order:
		_focus_target(way_selector)
		return
	elif _rail_entries.get(selected_page) in order:
		_focus_target(_rail_entries[selected_page])
		return
	_focus_target(order[0] if not order.is_empty() else self)


func _focus_target(target: Control) -> void:
	if not _opened or _closed:
		return
	_sync_focus_paths(_focus_order())
	if _pointer:
		retake_focus()
		return
	if not _can_focus(target):
		grab_focus()
		return
	target.grab_focus()


func _ensure_visible(target: Control) -> bool:
	var node := target.get_parent()
	while node != null and node != self:
		if node is ScrollContainer:
			var area := node as ScrollContainer
			area.ensure_control_visible(target)
			_schedule_tip_layout()
			return area.get_global_rect().has_point(target.get_global_rect().get_center())
		node = node.get_parent()
	return true


func _schedule_focus_reveal() -> void:
	_reveal_retries = 4
	# Wait for the containers to publish their new layout.
	_reconnect_focus_reveal.call_deferred()


func _reveal_current_focus() -> void:
	# Disconnect explicitly because scrolling can cancel a pending reveal during
	# the same process_frame emission.
	if get_tree().process_frame.is_connected(_reveal_current_focus):
		get_tree().process_frame.disconnect(_reveal_current_focus)
	if not _opened or _closed or _pointer:
		_reveal_retries = 0
		return
	var target := get_viewport().gui_get_focus_owner()
	if target in _focus_order():
		if not _ensure_visible(target) and _reveal_retries > 1:
			# Nested containers can publish their new scroll range a frame later.
			_reveal_retries -= 1
			_reconnect_focus_reveal.call_deferred()
		else:
			_reveal_retries = 0
		_schedule_tip_layout()
	else:
		_reveal_retries = 0


func _reconnect_focus_reveal() -> void:
	if _opened and not _closed and _reveal_retries > 0 and not get_tree().process_frame.is_connected(_reveal_current_focus):
		get_tree().process_frame.connect(_reveal_current_focus)


func _focus_changed(target: Control) -> void:
	if not _opened or _closed:
		return
	var order := _focus_order()
	if target in order and not _pointer:
		_last_focus = target
		_last_order = order
		if not target.focus_exited.is_connected(_defer_retake):
			target.focus_exited.connect(_defer_retake)
		# ScrollContainer updates its limits after layout. A newly built row may
		# need a second reveal once its scroll range is available.
		if not _ensure_visible(target):
			_schedule_focus_reveal()
	elif target != self or not _pointer:
		_defer_retake()


func _defer_retake() -> void:
	if _opened and not _closed:
		retake_focus.call_deferred()


func _step_focus(order: Array[Control], amount: int) -> void:
	if not _opened or _closed or order.is_empty():
		return
	var index := order.find(get_viewport().gui_get_focus_owner())
	if index == -1:
		index = -1 if amount > 0 else 0
	_focus_target(order[posmod(index + amount, order.size())])


func _sync_focus_paths(order: Array[Control]) -> void:
	if order == _path_order and selected_page == _path_page:
		return
	_path_order = order
	_path_page = selected_page
	if order.is_empty():
		return
	# These paths also constrain the engine's native GUI traversal when a game
	# uses the same actions as Godot's defaults.
	for i in order.size():
		var target := order[i]
		target.focus_next = target.get_path_to(order[(i + 1) % order.size()])
		target.focus_previous = target.get_path_to(order[posmod(i - 1, order.size())])
	var groups := _focus_groups()
	var selected: Control = _rail_entries.get(selected_page)
	for group_index in groups.size():
		var group: Array[Control] = groups[group_index]
		var left_group: Array = groups[group_index - 1] if group_index > 0 else []
		var right_group: Array = groups[group_index + 1] if group_index + 1 < groups.size() else []
		var left_target: Control = null
		var right_target: Control = null
		if not left_group.is_empty():
			left_target = selected if group_index == 2 and selected in left_group else left_group[0]
		if not right_group.is_empty():
			right_target = selected if group_index == 0 and selected in right_group else right_group[0]
		for i in group.size():
			var target := group[i]
			target.focus_neighbor_left = target.get_path_to(left_target if left_target != null else target)
			target.focus_neighbor_right = target.get_path_to(right_target if right_target != null else target)
			target.focus_neighbor_top = target.get_path_to(group[posmod(i - 1, group.size())])
			target.focus_neighbor_bottom = target.get_path_to(group[(i + 1) % group.size()])
	focus_next = get_path_to(order[0])
	focus_previous = get_path_to(order.back())
	for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		set_focus_neighbor(side, focus_next)


func _focus_order() -> Array[Control]:
	var order: Array[Control] = []
	for group in _focus_groups():
		order.append_array(group)
	return order


func _left_order() -> Array[Control]:
	var order: Array[Control] = []
	for selector in [network_selector, way_selector]:
		if _can_focus(selector):
			order.append(selector)
	order.append_array(_focusables(code_panel))
	order.append_array(_focusables(address_panel))
	return order


func _rail_order() -> Array[Control]:
	var order: Array[Control] = []
	for info in pages:
		var entry: Control = _rail_entries.get(info.id)
		if _can_focus(entry):
			order.append(entry)
	return order


func _page_order() -> Array[Control]:
	var order: Array[Control] = []
	if _can_focus(_back):
		order.append(_back)
	order.append_array(_focusables(page_body))
	if _can_focus(close_button):
		order.append(close_button)
	return order


func _focusables(node: Node) -> Array[Control]:
	var order: Array[Control] = []
	for child in node.get_children():
		if child is Control and (child as Control).is_visible_in_tree():
			if _can_focus(child):
				order.append(child)
			if not child.has_meta("button_part") or (child is Button and child in _list_entries):
				order.append_array(_focusables(child))
	return order


func _can_focus(target: Control) -> bool:
	if not is_instance_valid(target) or not target.is_visible_in_tree() or target.focus_mode != Control.FOCUS_ALL:
		return false
	if target.has_meta("button_part"):
		return _button_part(target).enabled()
	return not target is BaseButton or not (target as BaseButton).disabled
