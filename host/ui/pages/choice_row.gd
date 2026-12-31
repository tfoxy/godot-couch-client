extends PanelContainer
## A native focusable row with wrapping labels and a switch, lock or radio mark.

const Page := preload("page.gd")

var dialog: Control
var button: Button
var title: Label
var line: Label
var mark: Control
var _radio: bool
var _on := false
var _locked := false


func _init(host: Control, handler: Callable, radio: bool) -> void:
	dialog = host
	_radio = radio
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	replace_button(handler)
	var margin := MarginContainer.new()
	margin.name = "Margin"
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(margin)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(row)
	mark = Control.new()
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mark.size_flags_vertical = Control.SIZE_SHRINK_BEGIN if radio else Control.SIZE_SHRINK_CENTER
	mark.draw.connect(_draw_mark)
	row.add_child(mark)
	var lines := VBoxContainer.new()
	lines.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lines.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(lines)
	title = dialog._wrap_label(lines, "Title")
	line = dialog._wrap_label(lines, "Line")
	if not radio:
		row.move_child(mark, 1)


# A press belongs to the button with the state shown when it began.
func replace_button(handler: Callable) -> void:
	if is_instance_valid(button):
		remove_child(button)
		button.queue_free()
	button = Button.new()
	button.name = "Button"
	button.clip_text = true
	dialog._wire_button(button, handler)
	add_child(button)
	move_child(button, 0)


func refresh(caption: String, description: String, on: bool, locked: bool, spoken: String) -> void:
	title.text = caption
	line.text = description
	_on = on
	_locked = locked
	dialog._accessible(button, spoken)
	dialog._set_tip(button, caption, description)
	mark.queue_redraw()


func layout() -> void:
	var u: float = dialog.unit
	add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	for state in ["normal", "pressed", "hover"]:
		button.add_theme_stylebox_override(state, dialog._flat("raised" if state != "normal" else "surface", 10))
	button.add_theme_stylebox_override("focus", dialog._focus_style(10))
	var margin := get_node("Margin") as MarginContainer
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, roundi((4 if _radio or side == "left" else 0) * u))
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, roundi((12 if _radio else 3) * u))
	(margin.get_child(0) as HBoxContainer).add_theme_constant_override("separation", roundi(16 * u))
	(title.get_parent() as VBoxContainer).add_theme_constant_override("separation", roundi(Page.PAIR_GAP * u))
	dialog._font(title, 28, "text", true)
	dialog._font(line, 24, "muted")
	mark.custom_minimum_size = Vector2(32 if _radio else 62, 34) * u
	mark.queue_redraw()


func _draw_mark() -> void:
	var u: float = dialog.unit
	var center := mark.size / 2
	if _radio:
		mark.draw_circle(center, 16 * u, dialog.colours.accent if _on else dialog.colours.muted)
		mark.draw_circle(center, (6 if _on else 12) * u, dialog.colours.surface)
	elif _locked and _on:
		var side := Vector2.ONE * 28 * u
		mark.draw_texture_rect(dialog.icon_texture("lock"), Rect2(Vector2(mark.size.x - side.x - 3 * u, (mark.size.y - side.y) / 2), side),
			false, dialog.colours.muted)
	else:
		var style: StyleBoxFlat = dialog._flat("accent" if _on else "muted", 17)
		mark.draw_style_box(style, Rect2(Vector2.ZERO, mark.size))
		var x := mark.size.x - 17 * u if _on else 17 * u
		mark.draw_circle(Vector2(x, center.y), 13 * u, dialog.colours["on-accent"] if _on else dialog.colours.ground)
