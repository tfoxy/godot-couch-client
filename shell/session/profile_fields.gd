extends VBoxContainer
## The panel's list: the settings rows and the session page's buttons, one page
## at a time. Controls are stable for one session, so an incoming revision cannot
## erase a focused row or slider edit, and a size change keeps the selection.

const Texts = preload("res://shell/ui/texts.gd")

signal edit(method: String, args: Dictionary)
signal choose(kind: String, id: String, revision: int)
## Live view only: the player chose a frame limit.
signal rate_chosen(rate: int)
signal picture_resolution_chosen(value: float)
## The player chose which parts of the picture move on this device.
signal moving_effects_chosen(on: bool)
signal moving_particles_chosen(on: bool)
signal moving_background_chosen(on: bool)
## The player chose whether to hear the game, and how loud.
signal sound_chosen(on: bool)
signal sound_volume_chosen(percent: int)
signal row_selected(row: Row)
signal page_changed

const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")
const Schema = preload("res://shell/session/settings_schema.gd")
const Profile = preload("profile.gd")
const Kinds = preload("setting_kinds.gd")
const Row = preload("setting_row.gd")

enum Motion { NONE, WITHOUT_SHADERS, ALL }

const SESSION := "session"
## The single page that holds every setting when they all fit.
const SETTINGS := "settings"
const RATES: Array[int] = [30, 60]
static var SOUND_HELP := Texts.t("settings.sound_help")
const VOLUME_STEP := 5
## Enum options this short, and at most this many, are shown side by side.
const SEGMENT_LABEL := 12
const SEGMENTS := 3
## Beyond these, a range number is written in scientific notation.
const MAX_DECIMALS := 17

## The leave button belongs to the scene; the session page shows it below the list.
var leave: Control
var page := ""
## True while each group of settings has its own page.
var categories := false
var selected: Row
var join_draft: PlayerSettings.JoinDraft
## The row whose change was last sent out through `edit`.
var asked: Row

var _settings := {}
var _preset_row: Row
var _presets: Array[Dictionary] = []
## What each of them does now, without the unavailable settings.
var _preset_values: Array[Dictionary] = []
var _definitions: Array = []
var _join_rows: Array[Row] = []
var _frame_row: Row
var _resolution_row: Row
var _effects_row: Row
var _particles_row: Row
var _background_row: Row
var _sound_row: Row
var _volume_row: Row
var _other_page: Row
var _open_page := Callable()
var _headings := {}
var _session: Array[Control] = []
var _actions := {}
var _seats := {}
var _no_seats: Label
var _seat_heading: Label
var _seat_grid: GridContainer
var _available_seats: Array = []
var _revision := 0
var _state := {}
var _allowed := false


func clear() -> void:
	# Its buttons report the focus they lose on the way out.
	_preset_row = null
	for child: Node in get_children():
		remove_child(child)
		child.queue_free()
	_join_rows.clear()
	_settings.clear()
	_presets.clear()
	_preset_values.clear()
	_definitions = []
	_headings.clear()
	_session.clear()
	_actions.clear()
	_seats.clear()
	_frame_row = null
	_resolution_row = null
	_effects_row = null
	_particles_row = null
	_background_row = null
	_sound_row = null
	_volume_row = null
	_other_page = null
	_open_page = Callable()
	_no_seats = null
	_seat_heading = null
	_seat_grid = null
	asked = null
	selected = null
	page = ""
	categories = false
	_available_seats = []
	_state = {}
	_revision = 0


## Without a profile the only host setting is the frame limit of a live view.
## A picture has motion controls even when it has no host shaders.
func build(profile: Profile, motion := Motion.NONE, sound := false,
		device: PlayerSettings = null, online := true) -> void:
	clear()
	if device != null:
		_build_device(device)
	if online:
		if profile == null:
			_build_frame_limit()
		else:
			_build_session(profile.definitions)
			_build_settings(profile)
		# Leave is below this, so that it is not one more game button.
		_session.append(_heading(Texts.t("session.title"), false))
	if motion != Motion.NONE:
		_build_picture_resolution()
		_build_motion(motion == Motion.ALL)
	if sound:
		_build_sound()
	_arrange()


## Offers can change while the same device rows are kept, even with Settings open.
func set_other_page(open: Callable) -> bool:
	var changed := _open_page.is_valid() != open.is_valid()
	_open_page = open
	if open.is_valid() and _other_page == null:
		_other_page = _row(Texts.t("hosts.other_page"), Kinds.DEVICE, "OtherPage")
		_other_page.group = "advanced"
		_other_page.help = Texts.t("settings.opens_the_host_s_older_page_in")
		_other_page.add_link(func() -> void:
			if _open_page.is_valid():
				_open_page.call())
	return changed


func _build_device(device: PlayerSettings) -> void:
	var player := _device_row(Texts.t("join.name"), "SessionName", "controls")
	player.applies = "session"
	player.add_name(PlayerSettings.SESSION_NAME_BYTES)
	player.changed.connect(func(value: String) -> void:
		if join_draft != null and value == join_draft.player_name:
			return
		device.save_session_name(value)
		if join_draft != null:
			join_draft.player_name = device.session_name
		(player.control as LineEdit).text = device.session_name)
	_join_rows.append(player)
	var automatic := _device_switch(Texts.t("join.automatic"), "AutoJoin")
	automatic.changed.connect(func(on: bool) -> void:
		device.save_auto_join(on)
		if join_draft != null:
			join_draft.auto_join = on)
	var extra := _device_switch(Texts.t("settings.extra_controls"), "ExtraControls")
	var prediction := _device_switch(Texts.t("settings.prediction"), "LocalPrediction")
	extra.applies = "reconnect"
	prediction.applies = "reconnect"
	prediction.help = Texts.t("settings.requires_extra_controls_and_https")
	extra.changed.connect(func(on: bool) -> void:
		device.save_extra_controls(on)
		prediction.show_value(on and device.local_prediction, on))
	prediction.changed.connect(device.save_local_prediction)
	var keep := _device_switch(Texts.t("settings.awake"), "KeepScreenOn")
	keep.group = "display"
	keep.changed.connect(func(on: bool) -> void:
		device.save_keep_screen_on(on)
		keep.show_value(device.keep_screen_on, true))


func _device_switch(text: String, node_name: String) -> Row:
	var row := _device_row(text, node_name, "controls")
	row.add_switch()
	_join_rows.append(row)
	return row


## Kept rows need the latest device choices. A host update must leave an edit in progress alone.
func refresh_device(device: PlayerSettings) -> void:
	var field := $SessionName.control as LineEdit
	var player := join_draft.player_name if join_draft != null else device.session_name
	if not field.has_focus() and field.text != player:
		field.text = player
	$AutoJoin.show_value(join_draft.auto_join if join_draft != null else device.auto_join, true)
	$ExtraControls.show_value(device.extra_controls, true)
	$LocalPrediction.show_value(device.extra_controls and device.local_prediction, device.extra_controls)
	$KeepScreenOn.show_value(device.keep_screen_on, true)


func _build_session(data: Dictionary) -> void:
	var grid: GridContainer
	if not data.actions.is_empty():
		_session.append(_heading(Texts.t("session.game_controls"), false))
		grid = _grid("Actions")
	for item: Dictionary in data.actions:
		var action := _button(grid, item.label, "Action%d" % _actions.size())
		action.pressed.connect(_select.bind("action", item.id))
		_actions[item.id] = action
	if not data.seats.is_empty():
		_seat_heading = _heading(Texts.t("session.change_seat"), false)
		_session.append(_seat_heading)
		_no_seats = _heading(Texts.t("session.no_seats"), false)
		_no_seats.theme_type_variation = &"CouchMutedLabel"
		_session.append(_no_seats)
		_seat_grid = _grid("Seats")
	for item: Dictionary in data.seats:
		var seat := _button(_seat_grid, item.label, "Seat%d" % _seats.size())
		seat.pressed.connect(_select.bind("seat", item.id))
		_seats[item.id] = seat


func _build_settings(profile: Profile) -> void:
	var data := profile.definitions
	_definitions = data.settings
	var named: Array[Dictionary] = []
	for preset: Dictionary in data.presets:
		var items := Kinds.named(preset, data.settings)
		if Kinds.widest(items) == Kinds.UNKNOWN:
			continue
		_presets.append(preset)
		_preset_values.append(preset.values)
		named.append_array(items)
	if not _presets.is_empty():
		_preset_row = _row(Texts.t("settings.preset"), Kinds.widest(named), "Presets")
		var labels := PackedStringArray()
		for preset: Dictionary in _presets:
			labels.append(Layout.display_text(preset.label))
		if labels.size() == 1:
			_preset_row.add_toggle(labels[0], Texts.t("settings.custom"))
		elif labels.size() <= SEGMENTS:
			_preset_row.add_segments(labels, Texts.t("settings.custom"))
		else:
			_preset_row.add_stepper(labels, Texts.t("settings.custom"))
		_preset_row.changed.connect(_apply_preset)
		for button: Button in _preset_row.control.find_children("*", "Button", true, false):
			button.focus_entered.connect(_describe_presets)
			button.focus_exited.connect(_describe_presets)
	for item: Dictionary in data.settings:
		if profile.state.saved.has(item.key) and Kinds.supported(item) and Kinds.kind(item) != Kinds.UNKNOWN:
			_setting(item)


## When the last of a preset's settings takes effect.
static func _latest(items: Array[Dictionary]) -> String:
	var order := ["live", "reconnect", "session"]
	var found := 0
	for item: Dictionary in items:
		found = maxi(found, order.find(item.get("applies", "session")))
	return order[found]


## Whom a row's change reaches, its help and when it applies. The preset row
## speaks for the focused preset, else for those shown as current; while it
## shows Custom it has nothing to say.
func about(row: Row, focused: Control) -> Dictionary:
	if row != _preset_row:
		return {"affects": row.affects, "help": row.help, "applies": row.applies}
	var items: Array[Dictionary] = []
	for index: int in row.spoken(focused):
		items.append_array(Kinds.named({"values": _preset_values[index]}, _definitions))
	return {"affects": Kinds.widest(items), "help": "", "applies": _latest(items)}


func _describe_presets() -> void:
	if _preset_row == null or not is_inside_tree():
		return
	var spoken := about(_preset_row, get_viewport().gui_get_focus_owner())
	_preset_row.affects = spoken.affects
	_preset_row.applies = spoken.applies
	_preset_row.set_marked(Kinds.marked(spoken.affects))
	if selected == _preset_row:
		row_selected.emit(selected)


## The row the panel opens on: the first that can be used, else the first.
func opening_row() -> Row:
	var first: Row
	for rows: Array in _groups().values():
		for row: Row in rows:
			if row.focus_target() != null:
				return row
			if first == null:
				first = row
	return first


## A setting's value as the panel writes it.
static func value_text(item: Dictionary, value: Variant) -> String:
	match item.type:
		"bool":
			return Texts.t("common.on") if value else Texts.t("common.off")
		"range":
			return Texts.number(_fixed(Schema.range_value(item, roundf(Schema.range_ticks(item, value))), _decimals(item)))
	for option: Dictionary in item.options:
		if option.value == value:
			return Layout.display_text(option.label)
	return ""


## The fewest decimals that write every tick of a range to within a thousandth of
## a step, or -1 when no number of them does. A tick must read as its real value:
## 0.25 is never 0.2.
static func _decimals(item: Dictionary) -> int:
	var last := int(Schema.range_last_tick(item))
	var slack: float = item["step"] / 1000.0
	for decimals: int in MAX_DECIMALS + 1:
		var exact := true
		for tick: int in last + 1:
			var value := Schema.range_value(item, tick)
			exact = absf(_fixed(value, decimals).to_float() - value) <= slack
			if not exact:
				break
		if exact:
			return decimals
	return -1


static func _fixed(value: float, decimals: int) -> String:
	if decimals < 0:
		return String.num_scientific(value)
	var text := "%.*f" % [decimals, value]
	# Rounding can leave the sign on nothing.
	return text.trim_prefix("-") if text.to_float() == 0.0 else text


## One line for each All seats setting that a change or preset would give
## another value.
func describe_changes(profile: Profile, method: String, args: Dictionary) -> PackedStringArray:
	var patch := profile.available(profile.patch_of(method, args))
	var lines := PackedStringArray()
	for item: Dictionary in Kinds.named({"values": patch}, profile.definitions.settings):
		var saved: Variant = profile.state.saved.get(item.key)
		if Kinds.kind(item) == Kinds.ALL_SEATS and not Kinds.same(item, saved, patch[item.key]):
			lines.append(Texts.t("settings.change_description", {"name": Layout.display_text(item.label),
				"from": value_text(item, saved), "to": value_text(item, patch[item.key])}))
	return lines


func _build_frame_limit() -> void:
	_frame_row = _row(Texts.t("settings.frame_limit"), Kinds.SEAT, "Setting0")
	_frame_row.group = Kinds.GROUPS.keys()[0]
	var labels := PackedStringArray()
	for rate: int in RATES:
		labels.append(Texts.t("metrics.fps_ready", {"value": Texts.number(rate)}))
	_frame_row.add_segments(labels)
	_frame_row.applies = "live"
	_frame_row.changed.connect(func(index: int) -> void: rate_chosen.emit(RATES[index]))
	var buttons := _frame_row.control.get_children()
	for index: int in RATES.size():
		buttons[index].name = "Rate%d" % RATES[index]
		if owner != null:
			buttons[index].owner = owner
			buttons[index].unique_name_in_owner = true


func _build_picture_resolution() -> void:
	_resolution_row = _device_row(Texts.t("settings.picture_resolution"), "PictureResolution", "performance")
	_resolution_row.help = Texts.t("settings.picture_resolution_help")
	var labels := PackedStringArray()
	for value: float in PlayerSettings.PICTURE_RESOLUTIONS:
		labels.append(Texts.number(roundi(value * 100)) + "%")
	_resolution_row.add_segments(labels)
	_resolution_row.changed.connect(func(index: int) -> void:
		picture_resolution_chosen.emit(PlayerSettings.PICTURE_RESOLUTIONS[index]))


func _build_motion(effects: bool) -> void:
	if effects:
		_effects_row = _motion_switch(Texts.t("settings.moving_effects"), "MovingEffects",
				Texts.t("settings.moving_effects_help"), moving_effects_chosen)
	_particles_row = _motion_switch(Texts.t("settings.moving_particles"), "MovingParticles",
			Texts.t("settings.moving_particles_help"), moving_particles_chosen)
	_background_row = _motion_switch(Texts.t("settings.moving_background"), "MovingBackground",
			Texts.t("settings.moving_background_help"), moving_background_chosen)


func _motion_switch(text: String, node_name: String, help: String, chosen: Signal) -> Row:
	var row := _device_row(text, node_name, "performance")
	row.help = help
	row.add_switch()
	row.changed.connect(chosen.emit)
	return row


func _build_sound() -> void:
	_sound_row = _device_row(Texts.t("settings.sound"), "Sound", "sound")
	_sound_row.help = SOUND_HELP
	_sound_row.add_switch()
	_sound_row.changed.connect(func(on: bool) -> void: sound_chosen.emit(on))
	_volume_row = _device_row(Texts.t("settings.sound_volume"), "SoundVolume", "sound")
	_volume_row.add_slider(100.0 / VOLUME_STEP, func(tick: float) -> String: return Texts.number(roundi(tick) * VOLUME_STEP))
	_volume_row.changed.connect(func(tick: float) -> void: sound_volume_chosen.emit(roundi(tick) * VOLUME_STEP))


## A live row of this device.
func _device_row(text: String, node_name: String, group: String) -> Row:
	var row := _row(text, Kinds.DEVICE, node_name)
	row.group = group
	row.applies = "live"
	return row


## The rows the shell adds for this device, in the order shown.
func _device_rows() -> Array[Row]:
	var rows: Array[Row] = _join_rows.duplicate()
	for row: Row in [_resolution_row, _effects_row, _particles_row, _background_row, _sound_row, _volume_row]:
		if row != null:
			rows.append(row)
	return rows


func _setting(item: Dictionary) -> void:
	var row := _row(item.label, Kinds.kind(item), "Setting%d" % _settings.size())
	row.group = Kinds.group(item)
	row.help = Layout.display_text(item.get("help", ""))
	row.applies = item.get("applies", "session")
	match item.type:
		"bool":
			row.add_switch()
		"enum":
			var labels := PackedStringArray()
			var short: bool = item.options.size() > 1 and item.options.size() <= SEGMENTS
			for option: Dictionary in item.options:
				labels.append(Layout.display_text(option.label))
				short = short and labels[-1].length() <= SEGMENT_LABEL
			if short:
				row.add_segments(labels)
			else:
				row.add_stepper(labels)
		"range":
			row.add_slider(Schema.range_last_tick(item), func(tick: float) -> String:
				return value_text(item, Schema.range_value(item, tick)))
	row.changed.connect(_set_value.bind(item))
	_settings[item.key] = {"row": row, "definition": item}


func _row(text: String, of: String, node_name: String) -> Row:
	var row := Row.new(text, of)
	row.name = node_name
	add_child(row)
	row.picked.connect(select.bind(row))
	return row


## With `indent`, in line with the rows' labels.
func _heading(text: String, indent := true) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text = text
	label.theme_type_variation = &"CouchHeading"
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	add_child(label)
	if indent:
		var padding := StyleBoxEmpty.new()
		padding.content_margin_left = label.get_theme_constant("space_3", "Couch")
		label.add_theme_stylebox_override("normal", padding)
	label.custom_minimum_size.y = label.get_theme_constant("bar", "Couch")
	return label


## Equal columns, as many as fit at the theme's least width for a game button.
func _grid(node_name: String) -> GridContainer:
	var grid := GridContainer.new()
	grid.name = node_name
	grid.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(grid)
	var gap := grid.get_theme_constant("space_2", "Couch")
	grid.add_theme_constant_override("h_separation", gap)
	grid.add_theme_constant_override("v_separation", gap)
	grid.resized.connect(_fit_grid.bind(grid))
	_session.append(grid)
	return grid


func _fit_grid(grid: GridContainer) -> void:
	var gap := grid.get_theme_constant("h_separation")
	var least := grid.get_theme_constant("game_button", "Couch")
	grid.columns = maxi(1, floori((grid.size.x + gap) / (least + gap)))


func _button(grid: GridContainer, text: String, node_name: String) -> Button:
	var button := Button.new()
	button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	button.name = node_name
	button.text = Layout.display_text(text)
	button.accessibility_name = button.text
	button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(button)
	button.custom_minimum_size.y = button.get_theme_constant("touch", "Couch")
	return button


func select(row: Row) -> void:
	if selected == row:
		return
	if selected != null:
		selected.set_selected(false)
	selected = row
	if row != null:
		row.set_selected(true)
	row_selected.emit(row)


## Which rows are shown: the one place that decides it.
func _is_shown(row: Row) -> bool:
	if row == _preset_row or row == _frame_row or row in _device_rows():
		return true
	for key: String in _settings:
		if _settings[key].row == row:
			return key in _state.get("visible_keys", [])
	return false


## The shown rows of each group that has any, in the order the panel lists them.
## The preset row leads the first one, and the app's own sound the game's.
func _groups() -> Dictionary:
	var rows: Array[Row] = _join_rows.duplicate()
	if _frame_row != null:
		rows.append(_frame_row)
	for row: Row in [_sound_row, _volume_row]:
		if row != null:
			rows.append(row)
	for key: String in _settings:
		if _is_shown(_settings[key].row):
			rows.append(_settings[key].row)
	for row: Row in [_resolution_row, _effects_row, _particles_row, _background_row]:
		if row != null:
			rows.append(row)
	if _open_page.is_valid():
		rows.append(_other_page)
	var groups := {}
	for group: String in Kinds.GROUPS:
		var shown := rows.filter(func(row: Row) -> bool: return row.group == group)
		if not shown.is_empty():
			groups[group] = shown
	if _preset_row != null and _is_shown(_preset_row):
		_preset_row.group = Kinds.GROUPS.keys()[0] if groups.is_empty() else groups.keys()[0]
		if groups.is_empty():
			groups[_preset_row.group] = []
		groups[_preset_row.group].push_front(_preset_row)
	return groups


func pages() -> PackedStringArray:
	var result := PackedStringArray() if _session.is_empty() else PackedStringArray([SESSION])
	var groups := _groups()
	if groups.is_empty():
		return result
	if not categories:
		result.append(SETTINGS)
	else:
		result.append_array(PackedStringArray(groups.keys()))
	return result


## The page the panel opens on.
func first_page() -> String:
	var all := pages()
	if _session.is_empty():
		return "controls" if categories else SETTINGS
	return all[1] if all.size() > 1 else SESSION


## One page when every shown row and heading fits the list, else a page for each
## group. The panel asks on opening and on size changes only.
func decide(width: float, height: float) -> void:
	var total := 0.0
	var groups := _groups()
	for group: String in groups:
		total += _group_heading(group).get_combined_minimum_size().y
		for row: Row in groups[group]:
			total += row.height_for(width)
	categories = not groups.is_empty() and total > height
	if page.is_empty():
		return
	if page != SESSION:
		var group := selected.group if selected != null else ""
		show_page(group if categories and groups.has(group) else
				(first_page() if categories else SETTINGS))


func _group_heading(group: String) -> Label:
	if not _headings.has(group):
		var heading := _heading(Kinds.GROUPS[group].name)
		# A wrapping label reports a tall minimum before its first layout.
		heading.autowrap_mode = TextServer.AUTOWRAP_OFF
		_headings[group] = heading
	return _headings[group]


## Shows one page. A page that has nothing left gives way to the first one.
func show_page(id: String) -> void:
	page = id if id in pages() else first_page()
	_arrange()
	if page != SESSION:
		var rows := page_rows()
		if selected not in rows:
			select(rows[0] if not rows.is_empty() else null)
	page_changed.emit()


## The session page's game and seat buttons that can be used, in reading order.
func session_targets() -> Array[Control]:
	var targets: Array[Control] = []
	for button: Button in _actions.values() + _seats.values():
		if button.is_visible_in_tree() and not button.disabled:
			targets.append(button)
	return targets


## The settings rows of the current page, top to bottom.
func page_rows() -> Array[Row]:
	var rows: Array[Row] = []
	for child: Node in get_children():
		if child is Row and child.visible:
			rows.append(child)
	return rows


func _arrange() -> void:
	var session := page == SESSION
	for control: Control in _session:
		control.visible = session
	for id: String in _seats:
		_seats[id].visible = id in _available_seats
	if _seat_grid != null:
		_seat_grid.visible = session and not _available_seats.is_empty()
	if _no_seats != null:
		_no_seats.visible = session and _available_seats.is_empty()
	if leave != null:
		leave.visible = session
	var shown: Array[Control] = []
	var groups := _groups()
	for group: String in groups:
		if page != SETTINGS and page != group:
			continue
		if page == SETTINGS:
			shown.append(_group_heading(group))
		shown.append_array(groups[group])
	for index: int in shown.size():
		move_child(shown[index], index)
	for child: Node in get_children():
		if child is Row or child in _headings.values():
			child.visible = child in shown


func _select(kind: String, id: String) -> void:
	choose.emit(kind, id, _revision)


func _apply_preset(index: int) -> void:
	var preset := _presets[index]
	asked = _preset_row
	edit.emit("apply_preset", {"id": preset.id})


func _set_value(value: Variant, item: Dictionary) -> void:
	match item.type:
		"enum":
			value = item.options[value].value
		"range":
			value = Schema.range_value(item, value)
	asked = _settings[item.key].row
	edit.emit("change", {"patch": {item.key: value}})


## Applies the slider numbers that are waiting.
func commit() -> void:
	for key: String in _settings:
		_settings[key].row.commit()
	if _volume_row != null:
		_volume_row.commit()


## Puts sliders with a number that was not applied back to the saved one.
func drop_edits() -> void:
	for key: String in _settings:
		_settings[key].row.drop_edit()
	if _volume_row != null:
		_volume_row.drop_edit()


## The frame limit of a live view, with 0 for unknown.
func refresh_rate(rate: int, allowed: bool) -> void:
	if _frame_row != null:
		_frame_row.show_value(RATES.find(rate), allowed)


func refresh_picture_resolution(value: float) -> void:
	if _resolution_row != null:
		_resolution_row.show_value(PlayerSettings.PICTURE_RESOLUTIONS.find(value), true)


## `refused` is a session that goes without the host's shaders.
func refresh_motion(effects: bool, particles: bool, background: bool, refused := false) -> void:
	if _particles_row != null:
		_particles_row.show_value(particles, true)
		_background_row.show_value(background, true)
	if _effects_row == null:
		return
	if refused:
		_effects_row.help = Texts.t("settings.off_this_time_because_the_app_closed")
		_effects_row.applies = ""
	_effects_row.show_value(effects and not refused, not refused)


## `why` is what keeps a chosen sound from playing, or "". The switch stays usable,
## and the volume is usable while it is on.
func refresh_sound(on: bool, percent: int, why: String) -> void:
	if _sound_row == null:
		return
	var help := SOUND_HELP if why.is_empty() else why
	if _sound_row.help != help:
		_sound_row.help = help
		_sound_row.applies = "live" if why.is_empty() else ""
		if selected == _sound_row:
			row_selected.emit(selected)
	_sound_row.show_value(on, true)
	_volume_row.show_value(float(percent) / VOLUME_STEP, on)


## `allowed` is control of the host. Without it only settings of this device, and
## presets that name no other, can be changed.
func refresh(profile: Profile, allowed: bool, reset := false) -> void:
	var choices := profile.choices
	_revision = choices.get("revision", 0)
	for id: String in _actions:
		_actions[id].disabled = not allowed or id not in choices.get("actions", [])
	for id: String in _seats:
		_seats[id].disabled = not allowed
	if _available_seats != choices.get("seats", []):
		_available_seats = choices.get("seats", []).duplicate()
		_arrange()
	elif page == SESSION:
		_arrange()
	# A setting can become unavailable and leave the state as it was.
	var values: Array[Dictionary] = []
	for preset: Dictionary in _presets:
		values.append(profile.available(preset.values))
	if not reset and _allowed == allowed and _state == profile.state and _preset_values == values:
		return
	_preset_values = values
	_allowed = allowed
	_state = profile.state.duplicate(true)
	for key: String in _settings:
		var item: Dictionary = _settings[key].definition
		var value: Variant = _state.saved[key]
		match item.type:
			"enum":
				var current := -1
				for index: int in item.options.size():
					if item.options[index].value == value:
						current = index
				value = current
			"range":
				value = roundf(Schema.range_ticks(item, value))
		var row: Row = _settings[key].row
		row.show_value(value, allowed or row.affects == Kinds.DEVICE)
	if _preset_row != null:
		var current: Array = []
		var usable: Array = []
		for index: int in _presets.size():
			var id: String = _presets[index].id
			if id in _state.preset_ids:
				current.append(index)
			# A preset that does nothing now never becomes the current one, so the
			# stepper could not get past it.
			if Kinds.named({"values": values[index]}, _definitions).is_empty():
				continue
			if allowed or profile.device_only("apply_preset", {"id": id}):
				usable.append(index)
		_preset_row.show_value(current, not usable.is_empty(), usable)
		_describe_presets()
	if not page.is_empty():
		# A change can show or hide rows, which can empty the page.
		show_page(page)
