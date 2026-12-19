extends Control

signal closed

const PackSettings = preload("res://shell/storage/pack_settings.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")
const ScreenLayout = preload("screen_layout.gd")

var _pack_id: String
var _schema: Array
var _values: Dictionary

@onready var _fields: VBoxContainer = %Fields
@onready var _status: Label = %Status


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
	_pack_id = manifest["packId"]
	_schema = manifest["settings"]
	_values = PackSettings.load_values(_pack_id, _schema)
	_status.text = ""
	_render()
	show()
	_fit()


func _fit() -> void:
	ScreenLayout.fit_phone(self, $SafeArea)


func _render() -> void:
	for field: Node in _fields.get_children():
		_fields.remove_child(field)
		field.queue_free()
	%Reset.disabled = _schema.is_empty()
	if _schema.is_empty():
		_fields.add_child(_label("This pack has no settings."))
	for item: Dictionary in _schema:
		var key: String = item["key"]
		match item["type"]:
			"bool":
				var toggle := CheckButton.new()
				toggle.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
				toggle.text = ScreenLayout.display_text(item["label"])
				toggle.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
				toggle.custom_minimum_size.y = 44
				toggle.button_pressed = _values[key]
				toggle.toggled.connect(_change.bind(key))
				_fields.add_child(toggle)
			"enum":
				_fields.add_child(_label(item["label"]))
				var options := OptionButton.new()
				options.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
				options.fit_to_longest_item = false
				options.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
				options.custom_minimum_size.y = 44
				var items: Array = item["options"]
				for i: int in range(items.size()):
					options.add_item(ScreenLayout.display_text(items[i]["label"]))
					options.set_item_auto_translate_mode(i, Node.AUTO_TRANSLATE_MODE_DISABLED)
					if items[i]["value"] == _values[key]:
						options.select(i)
				options.item_selected.connect(_select.bind(item))
				_fields.add_child(options)
			"range":
				_add_range(item)


func _add_range(item: Dictionary) -> void:
	var key: String = item["key"]
	var row := HBoxContainer.new()
	_fields.add_child(row)
	var label: Label = _label(item["label"])
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	var number: Label = _label(String.num_scientific(_values[key]))
	# The value must stay readable; only the setting's label gives way when the row is narrow.
	number.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	number.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(number)
	var slider := HSlider.new()
	# Use integer slider steps so the control can represent any supported numeric scale.
	slider.max_value = SettingsSchema.range_last_tick(item)
	slider.step = 1
	slider.value = roundf(SettingsSchema.range_ticks(item, _values[key]))
	slider.custom_minimum_size.y = 32
	slider.value_changed.connect(_slide.bind(item, number))
	_fields.add_child(slider)


func _select(index: int, item: Dictionary) -> void:
	_change(item["options"][index]["value"], item["key"])


func _slide(ticks: float, item: Dictionary, label: Label) -> void:
	var value: float = SettingsSchema.range_value(item, ticks)
	label.text = String.num_scientific(value)
	_change(value, item["key"])


func _change(value: Variant, key: String) -> void:
	_values[key] = value
	_save()


func _reset() -> void:
	_values = PackSettings.resolve(_schema, {})
	_save()
	_render()


func _save() -> void:
	_status.text = "" if PackSettings.save(_pack_id, _values) == OK else "Could not save pack settings."


static func _label(value: String) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.text = ScreenLayout.display_text(value)
	return label
