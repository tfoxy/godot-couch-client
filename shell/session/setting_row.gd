extends PanelContainer
## One row of the session panel: a label, its mark and one control. The control
## moves below the label when both do not fit side by side.

## The player selected the row, by touching it or by focusing its control.
const Texts = preload("res://shell/ui/texts.gd")

signal picked
## A switch or single button sends a bool, segments and a stepper send the
## choice's index, and a slider sends the committed tick.
signal changed(value: Variant)

const Layout = preload("res://shell/ui/screen_layout.gd")
const Kinds = preload("setting_kinds.gd")
const SwitchDrawing = preload("res://shell/ui/switch_drawing.gd")

## How long a slider waits after the last key before it applies its number.
const COMMIT_DELAY := 0.6
static var ON := Texts.t("accessibility.on")
static var OFF := Texts.t("accessibility.off")


class Body extends Container:
	var title: Label
	var mark: Label
	var control: Control
	## Fits the control into a width before it is measured.
	var fit := Callable()
	var _height := 0.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_PASS
		size_flags_horizontal = Control.SIZE_EXPAND_FILL

	func _get_minimum_size() -> Vector2:
		return Vector2(0, maxf(_height, get_theme_constant("row", "Couch")))

	func _notification(what: int) -> void:
		if what != NOTIFICATION_SORT_CHILDREN:
			return
		var height := arrange(size.x, true)
		if not is_equal_approx(height, _height):
			_height = height
			update_minimum_size()

	func _text_width(label: Label) -> float:
		return ceilf(label.get_theme_font("font").get_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, -1,
				label.get_theme_font_size("font_size")).x) + 1

	func _wrapped_height(label: Label, width: float) -> float:
		label.size = Vector2(width, label.size.y)
		return label.get_minimum_size().y

	## The row's height at a width; with `place`, also puts the children there.
	func arrange(width: float, place: bool) -> float:
		var gap: float = get_theme_constant("space_2", "Couch")
		var row: float = get_theme_constant("row", "Couch")
		if control is LinkButton:
			var height := maxf(row, control.get_combined_minimum_size().y)
			if place:
				fit_child_in_rect(control, Rect2(0, 0, width, height))
			return height
		if fit.is_valid():
			fit.call(width)
		var wanted := control.get_combined_minimum_size()
		var natural := _text_width(title)
		var column := width - wanted.x - gap
		var mark_size := Vector2.ZERO
		if mark != null:
			mark_size = mark.get_combined_minimum_size()
		# The title can wrap, but the scope mark below it needs its full width.
		var stacked := column < maxf(mark_size.x, minf(natural, title.get_theme_font_size("font_size") * 10.0))
		if stacked:
			column = width
		var title_width := minf(natural, column)
		var title_height := _wrapped_height(title, title_width)
		var inline := mark != null and natural + gap + mark_size.x <= column
		var text_height := title_height
		if mark != null:
			text_height = maxf(title_height, mark_size.y) if inline else title_height + mark_size.y
		var pad := gap / 2
		var height := maxf(row, maxf(text_height + pad * 2, wanted.y))
		if stacked:
			height = maxf(row, text_height + wanted.y + pad * 2)
		if not place:
			return height
		var top := pad if stacked else (height - text_height) / 2
		fit_child_in_rect(title, Rect2(0, top + ((text_height - title_height) / 2 if inline else 0.0),
				title_width, title_height))
		if mark != null:
			var at := Vector2(title_width + gap, top + (text_height - mark_size.y) / 2) if inline \
					else Vector2(0, top + title_height)
			fit_child_in_rect(mark, Rect2(at, mark_size))
		var control_width := minf(wanted.x, width)
		var y := height - pad - wanted.y if stacked else (height - wanted.y) / 2
		fit_child_in_rect(control, Rect2(width - control_width, y, control_width, wanted.y))
		return height


var title: Label
var mark: Label
var control: Control
var body := Body.new()
## One of the Kinds values.
var affects := Kinds.UNKNOWN
var help := ""
var applies := ""
var group := ""
## True while a slider shows a number that is not applied yet.
var pending := false

var _type := ""
var _labels: PackedStringArray
## The width of a stepper's longest name or a slider's longest number on one line.
var _widest := 0.0
var _buttons: Array[Button] = []
var _value_label: Label
var _slider: HSlider
var _timer: Timer
var _format: Callable
var _dragging := false
var _saved := 0.0
var _index := -1
## The choices shown as current, when there can be several.
var _current: Array = []
## The choice last stepped to. Several presets can match at once, and a stepper
## that showed the first of them could never get past it.
var _stepped := -1
var _enabled := true
## The choices that can be used; empty when all of them can.
var _usable: Array = []
var _press := Vector2.INF
var _switch := SwitchDrawing.new()


func _init(text := "", of := Kinds.UNKNOWN) -> void:
	affects = of
	theme_type_variation = &"CouchListRow"
	mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(body)
	title = _text(Layout.display_text(text))
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.title = title
	body.add_child(title)
	if Kinds.marked(of):
		mark = _text(Kinds.KINDS[of].name)
		mark.theme_type_variation = &"CouchAllSeatsMark"
		body.mark = mark
		body.add_child(mark)


func set_selected(selected: bool) -> void:
	theme_type_variation = &"CouchRow" if selected else &"CouchListRow"


## Its space is kept while it does not apply, so that nothing moves under a
## finger.
func set_marked(on: bool) -> void:
	if mark != null:
		mark.visible = on


## The choices the row speaks for: the one whose control is `focused`, else
## those shown as current. A stepper's arrows stand for none.
func spoken(focused: Control) -> Array:
	if _type != "stepper" and focused is Button and focused in _buttons:
		return [_buttons.find(focused)]
	return _current.filter(func(index: int) -> bool: return index >= 0)


## The height this row needs in a list of the given width.
func height_for(width: float) -> float:
	var style := get_theme_stylebox("panel")
	return maxf(body.arrange(width - style.get_minimum_size().x, false), get_theme_constant("row", "Couch")) \
			+ style.get_minimum_size().y


func add_link(open: Callable) -> void:
	var link := LinkButton.new()
	link.text = title.text
	link.focus_mode = Control.FOCUS_ALL
	title.hide()
	link.custom_minimum_size.y = get_theme_constant("touch", "Couch")
	link.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	link.focus_entered.connect(picked.emit)
	link.pressed.connect(open)
	_type = "link"
	_set_control(link)


func add_name(limit: int) -> void:
	_type = "name"
	var field := LineEdit.new()
	field.accessibility_name = title.text
	field.max_length = limit
	# The settings open with the focus here, which must not cover them with the keyboard. A tap shows it.
	field.virtual_keyboard_show_on_focus = false
	field.focus_entered.connect(picked.emit)
	field.focus_exited.connect(func() -> void: changed.emit(field.text))
	field.text_submitted.connect(func(text: String) -> void:
		changed.emit(text)
		field.unedit())
	_set_control(field)


func add_switch() -> void:
	_type = "switch"
	var button := _button("", &"")
	button.toggle_mode = true
	var empty := StyleBoxEmpty.new()
	for style: String in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		button.add_theme_stylebox_override(style, empty)
	button.draw.connect(_draw_switch.bind(button))
	button.toggled.connect(func(on: bool) -> void:
		_name_switch(on)
		changed.emit(on))
	_set_control(button)


## One button for a preset row with a single preset.
func add_toggle(label: String, empty_text := "") -> void:
	_type = "toggle"
	_labels = PackedStringArray([Layout.display_text(label)])
	var box := _box()
	box.set_meta("choices", true)
	_add_custom_label(box, empty_text)
	var button := _button(_labels[0], &"CouchSegment")
	button.toggle_mode = true
	button.pressed.connect(func() -> void: changed.emit(0))
	_buttons = [button]
	box.add_child(button)
	_set_control(box)


## With `empty_text`, shown while no segment is current.
func add_segments(labels: PackedStringArray, empty_text := "") -> void:
	_type = "segments"
	_labels = labels
	var box := _box()
	box.add_theme_constant_override("separation", 0)
	box.set_meta("choices", true)
	_add_custom_label(box, empty_text)
	for index: int in labels.size():
		var button := _button(labels[index], &"CouchSegment")
		button.toggle_mode = true
		button.pressed.connect(func() -> void: changed.emit(index))
		_buttons.append(button)
		box.add_child(button)
	_set_control(box)


## With `empty_text`, shown while no choice is current.
func add_stepper(labels: PackedStringArray, empty_text := "") -> void:
	_type = "stepper"
	_labels = labels
	var box := _box()
	for step: int in [-1, 1]:
		var button := _button("", &"CouchArrowButton")
		button.name = "Previous" if step < 0 else "Next"
		button.icon = load("res://shell/ui/icons/%s.svg" % ("left" if step < 0 else "right"))
		button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		button.pressed.connect(_step.bind(step))
		_buttons.append(button)
	_value_label = _text(empty_text)
	_value_label.set_meta("empty", empty_text)
	_value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_value_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	box.add_child(_buttons[0])
	box.add_child(_value_label)
	box.add_child(_buttons[1])
	_set_control(box)


## `format` turns a tick into the number shown beside the slider.
func add_slider(last_tick: float, format: Callable) -> void:
	_type = "slider"
	_format = format
	var box := _box()
	_value_label = _text("")
	_value_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_slider = HSlider.new()
	_slider.name = "Slider"
	_slider.max_value = last_tick
	_slider.step = 1
	_slider.scrollable = false
	_slider.size_flags_vertical = Control.SIZE_FILL
	_slider.accessibility_name = title.text
	_slider.value_changed.connect(_preview)
	_slider.drag_started.connect(func() -> void:
		_dragging = true
		_timer.stop())
	_slider.drag_ended.connect(func(_value_changed: bool) -> void:
		_dragging = false
		commit())
	# Deferred: focus is also lost while rows are being hidden, and applying a
	# number then would rearrange the list inside that change.
	_slider.focus_exited.connect(commit, CONNECT_DEFERRED)
	_timer = Timer.new()
	_timer.one_shot = true
	_timer.wait_time = COMMIT_DELAY
	_timer.timeout.connect(commit)
	box.add_child(_value_label)
	box.add_child(_slider)
	box.add_child(_timer)
	_set_control(box)


## Applies a slider number that is waiting.
func commit() -> void:
	if not pending or _dragging:
		return
	_timer.stop()
	pending = false
	if _enabled and _slider.value != _saved:
		changed.emit(_slider.value)


## Ends an edit without applying it. A slider that is hidden during a drag never
## reports the drag's end.
func drop_edit() -> void:
	if not pending and not _dragging:
		return
	_timer.stop()
	pending = false
	_dragging = false
	_slider.set_value_no_signal(_saved)
	_value_label.text = _format.call(_saved)


## Shows the saved value: a bool, the current choice's index (-1 for none), a
## list of current indices, or a slider tick. A number being edited is kept.
## `usable` limits the choices of an enabled row.
func show_value(value: Variant, enabled: bool, usable: Array = []) -> void:
	_enabled = enabled
	_usable = usable
	match _type:
		"switch":
			var button := control as Button
			button.set_pressed_no_signal(value)
			button.disabled = not enabled
			_name_switch(value)
			button.queue_redraw()
		"toggle", "segments":
			var current: Array = value if value is Array else [value]
			_current = current
			for index: int in _buttons.size():
				var on: bool = index in current
				var button := _buttons[index]
				button.set_pressed_no_signal(on)
				button.disabled = not enabled or not _can(index)
				# No style shows both disabled and current, so a mark does.
				button.text = "• " + _labels[index] if on and button.disabled else _labels[index]
				var details := {"name": title.text, "value": _labels[index]}
				button.accessibility_name = Texts.t("accessibility.selected", details) if on else Texts.t("accessibility.choice", details)
			if control.has_meta("custom"):
				(control.get_meta("custom") as Label).visible = not current.any(
						func(index: int) -> bool: return index >= 0)
		"stepper":
			var current: Array = value if value is Array else [value]
			_index = _stepped if _stepped in current else (current[0] if not current.is_empty() else -1)
			_current = [_index]
			_value_label.text = _labels[_index] if _index >= 0 else str(_value_label.get_meta("empty"))
			_buttons[0].disabled = not enabled or _next(-1) < 0
			_buttons[1].disabled = not enabled or _next(1) < 0
			for button: Button in _buttons:
				var direction := Texts.t("accessibility.previous") if button == _buttons[0] else Texts.t("accessibility.next")
				button.accessibility_name = Texts.t("accessibility.stepper", {"name": title.text,
					"direction": direction, "value": _value_label.text})
		"slider":
			_saved = value
			_slider.editable = enabled
			_slider.focus_mode = Control.FOCUS_ALL if enabled else Control.FOCUS_NONE
			_slider.theme_type_variation = &"" if enabled else &"CouchDisabledSlider"
			_value_label.theme_type_variation = &"" if enabled else &"CouchDisabledValue"
			if not enabled:
				_dragging = false
				pending = false
				_timer.stop()
			if not pending and not _dragging:
				_slider.set_value_no_signal(_saved)
				_value_label.text = _format.call(_saved)


## Left or right on the focused control: the value before or after the current
## one, stopping at the ends. A slider handles keys itself.
func step(direction: int, focused: Control) -> void:
	if not _enabled:
		return
	match _type:
		"switch":
			(control as Button).button_pressed = direction > 0
		"segments":
			var at := _buttons.find(focused)
			if at < 0 or not _buttons[at].button_pressed:
				at = -1
				for index: int in _buttons.size():
					if _buttons[index].button_pressed:
						at = index
						break
			var next := _beside(at, direction)
			if next >= 0:
				_buttons[next].grab_focus()
				changed.emit(next)
		"stepper":
			_step(direction)
		"slider":
			_slider.value += -direction if _slider.is_layout_rtl() else direction


## The control that takes focus for this row, or null when none can.
func focus_target() -> Control:
	if not _enabled:
		return null
	match _type:
		"slider":
			return _slider
		"switch", "name", "link":
			return control
	for button: Button in _buttons:
		if button.button_pressed and not button.disabled:
			return button
	for button: Button in _buttons:
		if not button.disabled:
			return button
	return null


func _gui_input(event: InputEvent) -> void:
	if not event is InputEventMouseButton or event.button_index != MOUSE_BUTTON_LEFT:
		return
	if event.pressed:
		_press = event.global_position
	elif _press.distance_to(event.global_position) < get_theme_constant("touch", "Couch") / 4.0:
		picked.emit()


func _size_controls() -> void:
	var touch: float = get_theme_constant("touch", "Couch")
	for button: Button in control.find_children("*", "Button", true, false) \
			+ ([control] if control is Button else []):
		button.custom_minimum_size = Vector2(touch, touch)
		button.focus_entered.connect(picked.emit)
	if control.has_meta("custom"):
		# The space after the word keeps it off the first button.
		var custom: Label = control.get_meta("custom")
		custom.custom_minimum_size.x = ceilf(custom.get_theme_font("font").get_string_size(custom.text,
				HORIZONTAL_ALIGNMENT_LEFT, -1, custom.get_theme_font_size("font_size")).x) \
				+ get_theme_constant("space_2", "Couch")
	match _type:
		"name":
			control.custom_minimum_size.y = touch
		"switch":
			control.custom_minimum_size = Vector2(maxf(touch, get_theme_constant("switch_width", "Couch")
					+ get_theme_constant("space_2", "Couch")), touch)
		"stepper":
			for label: String in _labels + PackedStringArray([str(_value_label.get_meta("empty"))]):
				_widest = maxf(_widest, _line_width(_value_label, label))
		"slider":
			_slider.custom_minimum_size = Vector2(get_theme_constant("slider", "Couch"), touch)
			_slider.focus_entered.connect(picked.emit)
			# The number keeps one width, so the slider does not move under a finger.
			_widest = _widest_number()
			_value_label.custom_minimum_size.x = _widest
			for icon: String in ["grabber", "grabber_highlight", "grabber_disabled"]:
				_slider.add_theme_icon_override(icon, _sharp(get_theme_icon(icon, "HSlider")))


func _line_width(of: Control, text: String) -> float:
	return ceilf(of.get_theme_font("font").get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1,
			of.get_theme_font_size("font_size")).x) + 1


## Room for any tick's number. The ends have the most digits, each counted as
## wide as the widest one.
func _widest_number() -> float:
	var digit := "0"
	for other: String in "123456789":
		if _line_width(_value_label, other.repeat(8)) > _line_width(_value_label, digit.repeat(8)):
			digit = other
	var widest := 0.0
	for tick: float in [0.0, _slider.max_value]:
		var number: String = _format.call(tick)
		for other: String in "0123456789":
			number = number.replace(other, digit)
		widest = maxf(widest, _line_width(_value_label, number))
	return widest


## Keeps a control with names inside the row. Worked out from the font, so that
## it does not depend on how the control was laid out before.
func _fit_control(width: float) -> void:
	if _type == "name":
		control.custom_minimum_size.x = width
		return
	var box := control as BoxContainer
	if box == null:
		return
	if _type == "slider":
		# The number goes above the slider when they cannot share a line, and
		# wraps when the row alone is too narrow for it.
		var space := minf(_widest, width)
		_value_label.custom_minimum_size.x = space
		_value_label.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY if _widest > space else TextServer.AUTOWRAP_OFF
		if _widest > space:
			_value_label.size.x = space
		box.vertical = space + box.get_theme_constant("separation") + _slider.custom_minimum_size.x > width
		return
	if _type == "stepper":
		# A long name wraps in what the arrows leave. A wrapping label reports a
		# tall minimum until it has its width.
		var left := width - 2 * (_buttons[0].get_combined_minimum_size().x + box.get_theme_constant("separation"))
		var room := minf(_widest, minf(_value_label.get_theme_font_size("font_size") * 10.0, left))
		_value_label.custom_minimum_size.x = room
		_value_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if _widest > room else TextServer.AUTOWRAP_OFF
		if _widest > room:
			_value_label.size.x = room
		return
	if not box.has_meta("choices"):
		return
	# Choices that do not fit side by side go below one another, and a name that
	# is still too wide wraps.
	var touch: float = get_theme_constant("touch", "Couch")
	var needed: Array[float] = []
	var side_by_side := 0.0
	for button: Button in _buttons:
		needed.append(maxf(touch, _line_width(button, button.text)
				+ button.get_theme_stylebox("normal").get_minimum_size().x))
		side_by_side += needed[-1]
	if box.has_meta("custom") and (box.get_meta("custom") as Label).visible:
		side_by_side += (box.get_meta("custom") as Label).custom_minimum_size.x
	side_by_side += box.get_theme_constant("separation") * (box.get_child_count() - 1)
	box.vertical = side_by_side > width
	for index: int in _buttons.size():
		var button := _buttons[index]
		var wraps := box.vertical and needed[index] > width
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if wraps else TextServer.AUTOWRAP_OFF
		button.custom_minimum_size = Vector2(width if wraps else touch, touch)
		if wraps:
			button.size = Vector2(width, button.size.y)


static func _sharp(texture: Texture2D) -> Texture2D:
	if not texture is DPITexture:
		return texture
	return SwitchDrawing.raster((texture as DPITexture).get_source(), texture.get_size())


func _draw_switch(button: Button) -> void:
	var texture := _switch.texture(self, button.button_pressed, not button.disabled)
	var at := ((button.size - texture.get_size()) / 2).floor()
	button.draw_texture_rect(texture, Rect2(at, texture.get_size()), false)


func _name_switch(on: bool) -> void:
	control.accessibility_name = Texts.t("accessibility.switch", {"name": title.text, "state": ON if on else OFF})


func _preview(tick: float) -> void:
	_value_label.text = _format.call(tick)
	pending = true
	if not _dragging:
		_timer.start()


func _can(index: int) -> bool:
	return _usable.is_empty() or index in _usable


## The usable choice next to the current one, or -1 at an end. From no current
## choice, forwards starts at the first and back at the last.
func _next(step: int) -> int:
	return _beside(_index, step)


func _beside(index: int, step: int) -> int:
	var next := index + step
	if index < 0:
		next = 0 if step > 0 else _labels.size() - 1
	while next >= 0 and next < _labels.size():
		if _can(next):
			return next
		next += step
	return -1


func _step(step: int) -> void:
	var next := _next(step)
	if next >= 0:
		_stepped = next
		changed.emit(next)


func _set_control(node: Control) -> void:
	control = node
	control.name = "Value"
	body.control = control
	body.fit = _fit_control
	body.add_child(control)
	# The row is in the tree by now, so the theme's sizes can be read.
	_size_controls()


func _box() -> BoxContainer:
	var box := BoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_PASS
	return box


func _add_custom_label(box: BoxContainer, text: String) -> void:
	if text.is_empty():
		return
	var label := _text(text)
	label.theme_type_variation = &"CouchMutedLabel"
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	box.add_child(label)
	box.set_meta("custom", label)


func _text(text: String) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text = text
	return label


func _button(text: String, variation: StringName) -> Button:
	var button := Button.new()
	button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	button.text = text
	button.theme_type_variation = variation
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return button
