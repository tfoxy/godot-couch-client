extends Control

signal decided(approved: bool)

var _unsafe_name_characters := RegEx.create_from_string(
	r"[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{2028}\x{2029}\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]"
)

@onready var _safe_area: Control = $SafeArea
@onready var _margin: MarginContainer = $SafeArea/Margin
@onready var _publisher_name: Label = %PublisherName
@onready var _publisher_id: Label = %PublisherId
@onready var _fingerprint: Label = %Fingerprint
@onready var _origin: Label = %Origin
@onready var _approve_button: Button = %Approve
@onready var _cancel_button: Button = %Cancel


func _ready() -> void:
	_approve_button.pressed.connect(_submit.bind(true))
	_cancel_button.pressed.connect(_submit.bind(false))
	resized.connect(_layout_safe_area)
	_margin.minimum_size_changed.connect(_layout_safe_area)
	_layout_safe_area()
	_cancel_button.grab_focus()


func _notification(what: int) -> void:
	if is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_layout_safe_area()


func show_publisher(publisher_id: String, publisher_name: String, fingerprint: String, origin: String) -> void:
	_publisher_id.text = publisher_id
	_publisher_name.text = _unsafe_name_characters.sub(publisher_name, " ", true)
	_origin.text = origin
	var lines: PackedStringArray = []
	for start: int in [0, 32]:
		var groups: PackedStringArray = []
		for index: int in range(start, start + 32, 4):
			groups.append(fingerprint.substr(index, 4))
		lines.append(" ".join(groups))
	_fingerprint.text = "\n".join(lines)
	_layout_safe_area()


func approve_for_test() -> void:
	_approve_button.pressed.emit()


func _layout_safe_area() -> void:
	var available := Rect2(Vector2.ZERO, size)
	var display_area := Rect2(DisplayServer.get_display_safe_area())
	if display_area.has_area():
		display_area.position -= Vector2(DisplayServer.window_get_position())
		var safe: Rect2 = get_viewport().get_final_transform().affine_inverse() * display_area
		if available.intersects(safe):
			available = available.intersection(safe)
	if not available.has_area():
		return
	# Fit the complete details and actions inside the safe rectangle.
	var required: Vector2 = _margin.get_combined_minimum_size().max(Vector2(400, 360))
	var layout_scale: float = minf(available.size.x / required.x, available.size.y / required.y)
	_safe_area.position = available.position
	_safe_area.size = available.size / layout_scale
	_safe_area.scale = Vector2.ONE * layout_scale


func _submit(approved: bool) -> void:
	if is_visible_in_tree():
		hide()
		decided.emit(approved)
