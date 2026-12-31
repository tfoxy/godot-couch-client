extends Control

const Texts = preload("res://shell/ui/texts.gd")

signal decided(approved: bool)

const ScreenLayout = preload("screen_layout.gd")

## The sizes this fit has tried, and the smallest size it may still use once they have repeated.
var _tried: Array[Vector2] = []
var _floor := Vector2.ZERO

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
	resized.connect(_refit)
	_margin.minimum_size_changed.connect(_layout_safe_area)
	_refit()
	_cancel_button.grab_focus()


func _notification(what: int) -> void:
	if is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_refit()


func show_publisher(publisher_id: String, publisher_name: String, fingerprint: String, origin: String) -> void:
	_publisher_id.text = publisher_id
	_publisher_name.text = ScreenLayout.display_text(publisher_name)
	_origin.text = ScreenLayout.display_text(origin)
	var lines: PackedStringArray = []
	for start: int in [0, 32]:
		var groups: PackedStringArray = []
		for index: int in range(start, start + 32, 4):
			groups.append(fingerprint.substr(index, 4))
		lines.append(" ".join(groups))
	_fingerprint.text = "\n".join(lines)
	_refit()


func approve_for_test() -> void:
	_approve_button.pressed.emit()


func _refit() -> void:
	_tried.clear()
	_floor = Vector2.ZERO
	_layout_safe_area()


func _layout_safe_area() -> void:
	var available: Rect2 = ScreenLayout.safe_rect(self)
	if not available.has_area():
		return
	# Fit the complete details and actions inside the safe rectangle.
	var required: Vector2 = _margin.get_combined_minimum_size().max(Vector2(400, 360))
	# A wider area can need less height, which makes it narrower and higher again. When sizes repeat, take the
	# largest of the ones that lead to each other, and from then on only grow.
	if _floor == Vector2.ZERO:
		var first: int = _tried.find(required)
		if first == -1:
			_tried.append(required)
		elif first < _tried.size() - 1:
			for index: int in range(first, _tried.size()):
				_floor = _floor.max(_tried[index])
	if _floor != Vector2.ZERO:
		_floor = _floor.max(required)
		required = _floor
	var layout_scale: float = minf(available.size.x / required.x, available.size.y / required.y)
	_safe_area.position = available.position
	_safe_area.size = available.size / layout_scale
	_safe_area.scale = Vector2.ONE * layout_scale


func _submit(approved: bool) -> void:
	if is_visible_in_tree():
		hide()
		decided.emit(approved)


func _enter_tree() -> void:
	Texts.localize_scene(self)
