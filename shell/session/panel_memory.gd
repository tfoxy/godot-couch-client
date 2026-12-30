extends Node
## What the settings panel keeps while it is closed. The rows stay for a short time,
## so that opening it again does not build them, and then are freed. The page, the
## selected row and the scroll stay for as long as the player uses the same host.

const Fields = preload("profile_fields.gd")
const Attempt = preload("attempt.gd")

const KEEP_SECONDS := 120.0

var _fields: Fields
var _scroll: ScrollContainer
var _timer := Timer.new()
## What the rows were built for; empty while there are none.
var _built: Array = []
var _origin := ""
var _place := {}


func _init(fields: Fields, scroll: ScrollContainer) -> void:
	_fields = fields
	_scroll = scroll
	_timer.one_shot = true
	_timer.wait_time = KEEP_SECONDS
	_timer.timeout.connect(unload)
	add_child(_timer)


## True when the rows are still those for this session. Otherwise builds them.
func open(attempt: Attempt, effects: bool, sound: bool) -> bool:
	_timer.stop()
	var origin := attempt.host.origin if attempt.host != null else ""
	if origin != _origin:
		_origin = origin
		_place = {}
	var wanted := [attempt.get_instance_id(),
		attempt.profile.get_instance_id() if attempt.profile != null else 0, effects, sound]
	if wanted == _built:
		return true
	_fields.build(attempt.profile, effects, sound)
	_built = wanted
	if not _place.is_empty() and _fields.has_node(_place.row):
		_fields.select(_fields.get_node(_place.row))
	return false


## The page the player left, or the one that has its row now, or the first.
func page() -> String:
	if _place.is_empty():
		return _fields.first_page()
	var pages := _fields.pages()
	if _place.page in pages:
		return _place.page
	var row := _fields.selected
	return row.group if row != null and row.group in pages else _fields.first_page()


## `window` is the panel's size: the scroll means nothing at another one.
func close(window: Vector2) -> void:
	var row := _fields.selected
	_place = {"page": _fields.page, "row": NodePath(row.name) if row != null else ^"",
		"scroll": _scroll.scroll_vertical, "window": window}
	_timer.start()


## Frees the rows and keeps the place.
func unload() -> void:
	_timer.stop()
	if not _built.is_empty():
		_built = []
		_fields.clear()


func forget() -> void:
	unload()
	_place = {}


func has_place() -> bool:
	return not _place.is_empty()


func knows_scroll(window: Vector2) -> bool:
	return has_place() and _place.window == window


func scroll_back() -> void:
	_scroll.scroll_vertical = _place.scroll


## What takes the focus without moving the list: the selected row, or else the first
## one in view that can be used. Null when none can.
func target() -> Control:
	if _fields.page == Fields.SESSION:
		for button: Control in _fields.session_targets():
			if _in_view(button):
				return button
		return null
	var rows := _fields.page_rows()
	if _fields.selected in rows:
		rows.push_front(_fields.selected)
	for row: Fields.Row in rows:
		if row.focus_target() != null and _in_view(row):
			return row.focus_target()
	return null


func _in_view(control: Control) -> bool:
	var content := _scroll.get_child(0) as Control
	var top: float = (content.get_global_transform().affine_inverse() * control.global_position).y - _place.scroll
	return top >= -1 and top + control.size.y <= _scroll.size.y + 1
