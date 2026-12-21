extends VBoxContainer
## Stable controls for one profile. Availability updates only change button
## states, so an incoming revision cannot erase a focused row or slider edit.

signal edit(method: String, args: Dictionary, title: String)
signal choose(kind: String, id: String, revision: int)

const Layout = preload("res://shell/ui/screen_layout.gd")
const Schema = preload("res://shell/packs/settings_schema.gd")
const Profile = preload("profile.gd")
const MUTED := Color(0.68, 0.78, 0.88)

var _actions := {}
var _seats := {}
var _settings := {}
var _presets := {}
var _no_seats: Label
var _revision := 0
var _state := {}
var _allowed := false


func clear() -> void:
	for child: Node in get_children():
		remove_child(child)
		child.queue_free()
	_actions.clear()
	_seats.clear()
	_settings.clear()
	_presets.clear()
	_state = {}
	_revision = 0


func _label(text: String, size_px: int, parent: Control = null) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text = Layout.display_text(text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", size_px)
	(self if parent == null else parent).add_child(label)
	return label


func _button(text: String, node_name: String, parent: Control = null) -> Button:
	var button := Button.new()
	button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	button.name = node_name
	button.text = Layout.display_text(text)
	button.accessibility_name = button.text
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.custom_minimum_size.y = 44
	(self if parent == null else parent).add_child(button)
	return button


func build(profile: Profile) -> void:
	clear()
	var data := profile.definitions
	if not data.actions.is_empty():
		_label("Actions", 19)
	for item: Dictionary in data.actions:
		var action := _button(item.label, "Action%d" % _actions.size())
		action.pressed.connect(_select.bind("action", item.id))
		_actions[item.id] = action
	if not data.seats.is_empty():
		_label("Switch seats", 19)
		_no_seats = _label("No other seats available", 16)
		_no_seats.modulate = MUTED
	for item: Dictionary in data.seats:
		var seat := _button(item.label, "Seat%d" % _seats.size())
		seat.pressed.connect(_select.bind("seat", item.id))
		_seats[item.id] = seat
	if not data.presets.is_empty():
		_label("Presets", 19)
	for item: Dictionary in data.presets:
		var preset := _button(item.label, "Preset%d" % _presets.size())
		preset.toggle_mode = true
		preset.pressed.connect(_change.bind("apply_preset", {"id": item.id}, item.label))
		_presets[item.id] = preset
	for item: Dictionary in data.settings:
		if profile.state.saved.has(item.key):
			_setting(item)


func _select(kind: String, id: String) -> void:
	choose.emit(kind, id, _revision)


func _change(method: String, args: Dictionary, title: String) -> void:
	edit.emit(method, args, Layout.display_text(title))


func _setting(item: Dictionary) -> void:
	var row := VBoxContainer.new()
	row.name = "Setting%d" % _settings.size()
	add_child(row)
	var title := Layout.display_text(item.label)
	_label(title, 19, row)
	var help: String = item.get("help", "")
	if item.get("scope") == "host":
		help = "For everyone. " + help
	if not help.is_empty():
		_label(help, 15, row).modulate = MUTED
	var control: Control
	match item.type:
		"bool":
			var toggle := CheckButton.new()
			toggle.text = "Enabled"
			toggle.toggled.connect(_set_value.bind(item))
			control = toggle
		"enum":
			var options := OptionButton.new()
			options.fit_to_longest_item = false
			options.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			for option: Dictionary in item.options:
				options.add_item(Layout.display_text(option.label))
				options.set_item_auto_translate_mode(options.item_count - 1, Node.AUTO_TRANSLATE_MODE_DISABLED)
			options.item_selected.connect(_option.bind(item))
			control = options
		"range":
			var slider := HSlider.new()
			slider.max_value = Schema.range_last_tick(item)
			slider.step = 1
			var apply := _button("Apply", "Apply", row)
			slider.value_changed.connect(_preview.bind(item, apply))
			apply.pressed.connect(_set_range.bind(slider, item))
			control = slider
	control.custom_minimum_size.y = 44
	control.name = "Value"
	control.accessibility_name = title
	row.add_child(control)
	if control is HSlider:
		row.move_child(control, row.get_child_count() - 2)
	_settings[item.key] = {"row": row, "control": control, "definition": item}


func _preview(tick: float, item: Dictionary, apply: Button) -> void:
	var number := String.num_scientific(Schema.range_value(item, tick))
	apply.text = "Apply " + number
	apply.accessibility_name = Layout.display_text(item.label) + " · " + apply.text
	apply.disabled = not _allowed or tick == roundf(Schema.range_ticks(item, _state.saved[item.key]))


func _set_range(slider: HSlider, item: Dictionary) -> void:
	_set_value(Schema.range_value(item, slider.value), item)


func _option(index: int, item: Dictionary) -> void:
	_set_value(item.options[index].value, item)


func _set_value(value: Variant, item: Dictionary) -> void:
	_change("change", {"patch": {item.key: value}}, item.label)


func refresh(profile: Profile, allowed: bool, reset := false) -> void:
	var choices := profile.choices
	_revision = choices.get("revision", 0)
	for id: String in _actions:
		_actions[id].disabled = not allowed or id not in choices.get("actions", [])
	for id: String in _seats:
		_seats[id].visible = id in choices.get("seats", [])
		_seats[id].disabled = not allowed
	if not _seats.is_empty():
		_no_seats.visible = choices.get("seats", []).is_empty()
	if not reset and _allowed == allowed and _state == profile.state:
		return
	_allowed = allowed
	_state = profile.state
	for id: String in _presets:
		_presets[id].disabled = not allowed
		_presets[id].set_pressed_no_signal(id in _state.preset_ids)
	for key: String in _settings:
		var record: Dictionary = _settings[key]
		var item: Dictionary = record.definition
		var control: Control = record.control
		var value: Variant = _state.saved[key]
		record.row.visible = key in _state.visible_keys
		if control is HSlider:
			control.editable = allowed
			control.set_value_no_signal(roundf(Schema.range_ticks(item, value)))
			_preview(control.value, item, record.row.get_node("Apply"))
		elif control is OptionButton:
			control.disabled = not allowed
			for i: int in item.options.size():
				if item.options[i].value == value:
					control.select(i)
		elif control is CheckButton:
			control.disabled = not allowed
			control.set_pressed_no_signal(value)
