extends Control

const Texts = preload("res://shell/ui/texts.gd")

signal closed

const PackSettings = preload("res://shell/storage/pack_settings.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")
const ScreenLayout = preload("screen_layout.gd")

static var GROUP_LABELS := {"performance": Texts.t("settings.performance"),
	"display": Texts.t("settings.display"), "readability": Texts.t("settings.readability"),
	"controls": Texts.t("settings.controls"), "sound": Texts.t("settings.sound")}
static var IMPACT_LABELS: Dictionary = {"fps": Texts.t("metrics.fps"), "delay": Texts.t("pack.delay"), "sharpness": Texts.t("pack.sharpness"), "battery": Texts.t("pack.battery")}
const MUTED: Color = Color(0.68, 0.75, 0.83)

var _pack_settings: PackSettings
var _schema: Array
var _presets: Array
var _format: int
var _values: Dictionary
var _advanced_open: bool
var _compact: bool
var _visible_keys: Array
var _preset_ids: Array
var _rows: Dictionary[String, Control] = {}
var _groups: Dictionary[String, Control] = {}
var _controls: Dictionary[String, Control] = {}
var _range_numbers: Dictionary[String, Label] = {}
var _preset_buttons: Dictionary[Button, String] = {}

@onready var _fields: VBoxContainer = %Fields
@onready var _status: Label = %Status
@onready var _sections: BoxContainer = %Sections
@onready var _sidebar: VBoxContainer = %Sidebar
@onready var _preset_panel: VBoxContainer = %Presets
@onready var _area: Control = $SafeArea
@onready var _margin: MarginContainer = $SafeArea/Margin
@onready var _body: VBoxContainer = $SafeArea/Margin/Body
@onready var _header: HBoxContainer = $SafeArea/Margin/Body/Header
@onready var _heading: Label = $SafeArea/Margin/Body/Header/Heading
@onready var _reset_button: Button = %Reset
@onready var _session_note: Label = %SessionNote
@onready var _preset_scroll: ScrollContainer = %PresetScroll


func _ready() -> void:
	%Back.pressed.connect(func() -> void: closed.emit())
	%Reset.pressed.connect(_reset)
	resized.connect(_fit)
	_fit()


func _notification(what: int) -> void:
	if is_node_ready() and is_visible_in_tree() \
			and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func present(manifest: Dictionary) -> void:
	_schema = manifest["settings"]
	_format = manifest.get("format", 2)
	_presets = manifest["presets"] if _format == 3 else []
	_pack_settings = PackSettings.new(manifest["packId"], manifest)
	_refresh_state()
	_advanced_open = false
	_status.text = ""
	_status.visible = _format != 3
	_render()
	show()
	_fit()


func _fit() -> void:
	if _format != 3:
		_set_compact(false)
		_sections.vertical = true
		ScreenLayout.fit_phone(self, _area)
		return
	var available: Rect2 = ScreenLayout.safe_rect(self)
	# Extra-wide displays use the shell's phone scale so controls remain large.
	if available.size.x >= 2.0 * available.size.y:
		ScreenLayout.fit_phone(self, _area)
	else:
		var layout_size := Vector2(1100, 720) if available.size.x > available.size.y else Vector2(560, 720)
		ScreenLayout.fit_phone(self, _area, layout_size, 1.0)
	var landscape: bool = _area.size.x > _area.size.y
	_set_compact(landscape and _area.size.y <= 480)
	_sections.vertical = not landscape
	_sidebar.custom_minimum_size.x = 260 if landscape and not _compact else 0
	_preset_scroll.visible = _compact and not _preset_buttons.is_empty()
	for hint: Label in _preset_panel.find_children("*", "Label", true, false):
		_set_note_layout(hint, _compact)


func _set_compact(compact: bool) -> void:
	if _compact == compact:
		return
	_compact = compact
	if compact:
		_reset_button.reparent(_header, false)
		_session_note.reparent(_header, false)
		_header.move_child(_session_note, 1)
		_sidebar.reparent(_preset_scroll, false)
	else:
		_reset_button.reparent(_body, false)
		_sidebar.reparent(_sections, false)
		_sections.move_child(_sidebar, 0)
		_session_note.reparent(_sidebar, false)
		_preset_scroll.hide()
	_sidebar.size_flags_horizontal = Control.SIZE_EXPAND_FILL if compact else Control.SIZE_FILL
	_heading.add_theme_font_size_override("font_size", 24 if compact else 30)
	_heading.size_flags_horizontal = Control.SIZE_FILL if compact else Control.SIZE_EXPAND_FILL
	_session_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL if compact else Control.SIZE_FILL
	if compact:
		_session_note.add_theme_font_size_override("font_size", 14)
		_header.add_theme_constant_override("separation", 10)
	else:
		_session_note.remove_theme_font_size_override("font_size")
		_header.remove_theme_constant_override("separation")
	_margin.add_theme_constant_override("margin_left", 16 if compact else 24)
	_margin.add_theme_constant_override("margin_right", 16 if compact else 24)
	_margin.add_theme_constant_override("margin_top", 12 if compact else 16)
	_margin.add_theme_constant_override("margin_bottom", 12 if compact else 16)


static func _set_note_layout(label: Label, compact: bool) -> void:
	# Autowrap and overrun trimming must never be enabled together on a Label.
	if compact:
		label.autowrap_mode = TextServer.AUTOWRAP_OFF
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	else:
		label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART


func _render() -> void:
	_clear(_fields)
	_clear(_preset_panel)
	_rows.clear()
	_groups.clear()
	_controls.clear()
	_range_numbers.clear()
	_preset_buttons.clear()
	%Reset.disabled = _values.is_empty()
	%Note.visible = _format != 3
	_sidebar.visible = _format == 3
	if _values.is_empty():
		_fields.add_child(_label(Texts.t("pack.this_pack_has_no_settings")))
	if _format == 3:
		_render_groups()
		_render_presets()
		_refresh_visibility()
		_refresh_presets()
	else:
		_render_legacy()


func _render_legacy() -> void:
	for item: Dictionary in _schema:
		match item["type"]:
			"bool":
				var toggle: CheckButton = _toggle(item)
				toggle.text = ScreenLayout.display_text(item["label"])
				toggle.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
				_fields.add_child(toggle)
			"enum":
				_fields.add_child(_label(item["label"]))
				_fields.add_child(_options(item))
			"range":
				var row := HBoxContainer.new()
				_fields.add_child(row)
				var label: Label = _label(item["label"])
				label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				row.add_child(label)
				var number: Label = _number_label(item)
				row.add_child(number)
				_fields.add_child(_slider(item, number))


func _render_groups() -> void:
	for item: Dictionary in _schema:
		if not _values.has(item["key"]):
			continue
		var group: String = item.get("group", "performance")
		if not _groups.has(group):
			_groups[group] = _group(group)
		var rows: VBoxContainer = _groups[group].get_node("Rows")
		var row: Control = _setting_row(item)
		rows.add_child(row)
		_rows[item["key"]] = row
	# Build from schema order, then attach groups in presentation order.
	for group: String in SettingsSchema.GROUPS:
		if _groups.has(group):
			_fields.add_child(_groups[group])


func _group(group: String) -> VBoxContainer:
	var section := VBoxContainer.new()
	section.name = group
	section.add_theme_constant_override("separation", 6)
	if group == "advanced":
		var toggle := Button.new()
		toggle.name = "Toggle"
		toggle.text = Texts.t("pack.show_advanced")
		toggle.custom_minimum_size.y = 44
		toggle.pressed.connect(_toggle_advanced)
		section.add_child(toggle)
	else:
		var title: Label = _label(GROUP_LABELS[group])
		title.add_theme_font_size_override("font_size", 20)
		section.add_child(title)
	var rows := VBoxContainer.new()
	rows.name = "Rows"
	rows.add_theme_constant_override("separation", 6)
	section.add_child(rows)
	return section


func _setting_row(item: Dictionary) -> Control:
	var key: String = item["key"]
	var panel := PanelContainer.new()
	panel.name = key
	panel.add_theme_stylebox_override("panel", _card_style())
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	panel.add_child(row)
	var details := VBoxContainer.new()
	details.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	details.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	details.add_theme_constant_override("separation", 3)
	row.add_child(details)
	details.add_child(_label(item["label"]))
	if item.has("help"):
		details.add_child(_help_label(item["help"]))
	var tags := HFlowContainer.new()
	for impact: String in item.get("impact", []):
		tags.add_child(_chip(IMPACT_LABELS[impact]))
	if item.get("scope", "device") == "host":
		tags.add_child(_chip(Texts.t("pack.everyone")))
	if item.get("applies", "session") != "session":
		tags.add_child(_chip(Texts.t("pack.live") if item["applies"] == "live" else Texts.t("pack.reconnect")))
	if tags.get_child_count() > 0:
		details.add_child(tags)
	else:
		tags.free()
	var control: Control
	match item["type"]:
		"bool":
			control = _toggle(item)
		"enum":
			control = _options(item)
			control.custom_minimum_size.x = 144
		"range":
			var range_control := VBoxContainer.new()
			range_control.custom_minimum_size.x = 144
			var number: Label = _number_label(item)
			range_control.add_child(number)
			var slider: HSlider = _slider(item, number)
			slider.name = "Value"
			range_control.add_child(slider)
			_range_numbers[key] = number
			_controls[key] = slider
			control = range_control
	if item["type"] != "range":
		control.name = "Value"
		_controls[key] = control
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(control)
	return panel


func _render_presets() -> void:
	for preset: Dictionary in _presets:
		var values: Dictionary = {}
		for key: String in preset["values"]:
			if _values.has(key):
				values[key] = preset["values"][key]
		if values.is_empty():
			continue
		var card := VBoxContainer.new()
		card.add_theme_constant_override("separation", 3)
		_preset_panel.add_child(card)
		var button := Button.new()
		button.name = preset["id"]
		button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		button.text = ScreenLayout.display_text(preset["label"])
		button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		button.custom_minimum_size.y = 44
		button.toggle_mode = true
		var selected_style: StyleBoxFlat = _card_style()
		selected_style.bg_color = Color(0.16, 0.29, 0.40)
		selected_style.border_color = Color(0.52, 0.76, 0.92)
		selected_style.set_border_width_all(1)
		button.add_theme_stylebox_override("pressed", selected_style)
		button.add_theme_stylebox_override("hover_pressed", selected_style)
		button.pressed.connect(_apply_preset.bind(preset["id"]))
		card.add_child(button)
		_preset_buttons[button] = preset["id"]
		if preset.has("hint"):
			card.add_child(_help_label(preset["hint"]))
	%PresetsHeading.visible = not _preset_buttons.is_empty()
	_preset_panel.visible = not _preset_buttons.is_empty()


func _refresh_state() -> void:
	var state: Dictionary = _pack_settings.state()
	_values = state["saved"]
	_visible_keys = state["visible_keys"]
	_preset_ids = state["preset_ids"]


func _refresh_visibility() -> void:
	var shown_groups: Dictionary[String, bool] = {}
	for item: Dictionary in _schema:
		var key: String = item["key"]
		if not _rows.has(key):
			continue
		var visible_now: bool = key in _visible_keys
		_rows[key].visible = visible_now
		if visible_now:
			shown_groups[item.get("group", "performance")] = true
	for group: String in _groups:
		_groups[group].visible = shown_groups.has(group)
	if _groups.has("advanced"):
		var advanced: Control = _groups["advanced"]
		advanced.get_node("Rows").visible = _advanced_open
		advanced.get_node("Toggle").text = Texts.t("pack.hide_advanced") if _advanced_open else Texts.t("pack.show_advanced")


func _refresh_presets() -> void:
	for button: Button in _preset_buttons:
		button.set_pressed_no_signal(_preset_buttons[button] in _preset_ids)


func _toggle_advanced() -> void:
	_advanced_open = not _advanced_open
	_refresh_visibility()


func _apply_preset(id: String) -> void:
	_edit("apply_preset", {"id": id, "confirm_host": true})


func _sync_controls() -> void:
	for item: Dictionary in _schema:
		var key: String = item["key"]
		if not _controls.has(key):
			continue
		var control: Control = _controls[key]
		match item["type"]:
			"bool":
				(control as CheckButton).set_pressed_no_signal(_values[key])
			"enum":
				_select_option(control as OptionButton, item)
			"range":
				(control as HSlider).set_value_no_signal(roundf(SettingsSchema.range_ticks(item, _values[key])))
				_range_numbers[key].text = Texts.number(String.num_scientific(_values[key]))


func _toggle(item: Dictionary) -> CheckButton:
	var key: String = item["key"]
	var toggle := CheckButton.new()
	toggle.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	toggle.custom_minimum_size = Vector2(44, 44)
	toggle.button_pressed = _values[key]
	toggle.toggled.connect(_change.bind(key))
	return toggle


func _options(item: Dictionary) -> OptionButton:
	var options := OptionButton.new()
	options.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	options.fit_to_longest_item = false
	options.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	options.custom_minimum_size.y = 44
	if _format == 3:
		options.get_popup().add_theme_constant_override("v_separation", 28)
	for i: int in range(item["options"].size()):
		options.add_item(ScreenLayout.display_text(item["options"][i]["label"]))
		options.set_item_auto_translate_mode(i, Node.AUTO_TRANSLATE_MODE_DISABLED)
	_select_option(options, item)
	options.item_selected.connect(_select.bind(item))
	return options


func _select_option(options: OptionButton, item: Dictionary) -> void:
	for i: int in range(item["options"].size()):
		if item["options"][i]["value"] == _values[item["key"]]:
			options.select(i)
			return


func _number_label(item: Dictionary) -> Label:
	var number: Label = _label(Texts.number(String.num_scientific(_values[item["key"]])))
	# Keep the value readable even when the setting's label gives way.
	number.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	number.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	return number


func _slider(item: Dictionary, number: Label) -> HSlider:
	var slider := HSlider.new()
	# Use integer slider steps so the control can represent any supported numeric scale.
	slider.max_value = SettingsSchema.range_last_tick(item)
	slider.step = 1
	slider.value = roundf(SettingsSchema.range_ticks(item, _values[item["key"]]))
	slider.custom_minimum_size.y = 44 if _format == 3 else 32
	slider.value_changed.connect(_slide.bind(item, number))
	return slider


func _select(index: int, item: Dictionary) -> void:
	_change(item["options"][index]["value"], item["key"])


func _slide(ticks: float, item: Dictionary, label: Label) -> void:
	var value: float = SettingsSchema.range_value(item, ticks)
	label.text = Texts.number(String.num_scientific(value))
	_change(value, item["key"])


func _change(value: Variant, key: String) -> void:
	_edit("change", {"patch": {key: value}, "confirm_host": true})


func _reset() -> void:
	var defaults: Dictionary = PackSettings.resolve(_schema, {}, _format, _presets)
	_edit("change", {"patch": defaults, "confirm_host": true}, true)


func _edit(method: String, input: Dictionary, reset: bool = false) -> void:
	# This screen edits the next entry's saved choices while no pack is running.
	var result: Dictionary = _pack_settings.edit(method, input)
	_refresh_state()
	if _format == 3:
		_sync_controls()
		_refresh_visibility()
		_refresh_presets()
	elif reset or not result.get("ok", false):
		_render()
	_status.text = "" if result.get("ok", false) else Texts.t("pack.could_not_save_pack_settings")
	_status.visible = _format != 3 or not _status.text.is_empty()


static func _clear(container: Container) -> void:
	for child: Node in container.get_children():
		container.remove_child(child)
		child.queue_free()


static func _label(value: String) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.text = ScreenLayout.display_text(value)
	return label


static func _help_label(value: String) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text = ScreenLayout.display_text(value)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 14)
	label.add_theme_color_override("font_color", MUTED)
	return label


static func _card_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.095, 0.13, 0.18)
	style.set_corner_radius_all(6)
	style.content_margin_left = 10
	style.content_margin_right = 10
	style.content_margin_top = 6
	style.content_margin_bottom = 6
	return style


static func _chip(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 12)
	label.add_theme_color_override("font_color", Color(0.8, 0.87, 0.95))
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.16, 0.23, 0.31)
	style.set_corner_radius_all(4)
	style.content_margin_left = 6
	style.content_margin_right = 6
	style.content_margin_top = 2
	style.content_margin_bottom = 2
	label.add_theme_stylebox_override("normal", style)
	return label


func _enter_tree() -> void:
	Texts.localize_scene(self)
