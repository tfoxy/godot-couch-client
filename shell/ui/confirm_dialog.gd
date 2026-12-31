extends CanvasLayer

## Asks for confirmation. A CanvasLayer keeps the prompt above a pack's stream and
## out of the canvas transform a pack may adopt; the panel scales like the shell's screens.

const Texts = preload("res://shell/ui/texts.gd")

signal confirmed
signal cancelled

const ScreenLayout = preload("screen_layout.gd")
## After one of these the release of a held button may never arrive.
const AWAY: Array[int] = [Node.NOTIFICATION_APPLICATION_FOCUS_OUT,
		Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT, Node.NOTIFICATION_APPLICATION_PAUSED]


## The presses a dialog or panel used. Their releases are used too, even when it
## has closed by then, so none of them reaches what is behind it.
class Presses:
	## A held gamepad direction repeats after and at these, as the engine's
	## slider does.
	const DELAY := 0.5
	const PERIOD := 0.05

	var _held := {}
	## The gamepad button or tilt whose direction repeats, which way, and how soon.
	var _repeating := ""
	var _direction := Vector2i.ZERO
	var _wait := 0.0

	func use(node: Node, event: InputEvent) -> void:
		note(event)
		node.get_viewport().set_input_as_handled()

	## For a press that the node's own control goes on to handle.
	func note(event: InputEvent) -> void:
		_held[_id(event)] = true

	## A gamepad sends no repeats for a held button, so the owner of the press
	## asks for them. Keys bring their own.
	func repeat(event: InputEvent, direction: Vector2i) -> void:
		if event is InputEventJoypadButton or event is InputEventJoypadMotion:
			_repeating = _id(event)
			_direction = direction
			_wait = DELAY

	## The direction to repeat in this frame, or none.
	func due(delta: float) -> Vector2i:
		if _repeating.is_empty():
			return Vector2i.ZERO
		_wait -= delta
		if _wait > 0:
			return Vector2i.ZERO
		_wait += PERIOD
		return _direction

	func stop_repeating() -> void:
		_repeating = ""

	## Ends the repeating of a tilt that was centred or turned.
	func untilt(event: InputEventJoypadMotion) -> void:
		if _repeating == _id(event):
			stop_repeating()

	func clear() -> void:
		_held.clear()
		stop_repeating()

	func holds_button(button: JoyButton) -> bool:
		return _held.keys().any(func(id: String) -> bool: return id.ends_with("/button %d" % button))

	## True for the release of a used press, which is then handled. So are its
	## repeats once the owner no longer takes input; until then they pass.
	func released(node: Node, event: InputEvent, listening: bool) -> bool:
		var id := _id(event)
		if not _held.has(id):
			return false
		if event.is_echo():
			if listening:
				return false
		else:
			if id == _repeating:
				stop_repeating()
			_held.erase(id)
			# A new press: the release of the old one never arrived.
			if event.is_pressed():
				return false
		node.get_viewport().set_input_as_handled()
		return true

	static func _id(event: InputEvent) -> String:
		if event is InputEventKey:
			var key := event as InputEventKey
			return "key %d" % (key.physical_keycode if key.physical_keycode else key.keycode)
		if event is InputEventJoypadButton:
			return "pad %d/button %d" % [event.device, (event as InputEventJoypadButton).button_index]
		if event is InputEventJoypadMotion:
			return "pad %d/axis %d" % [event.device, (event as InputEventJoypadMotion).axis]
		return ""


## Gamepad A and B are not in the engine's ui_accept and ui_cancel, and the
## project's input map is left alone.
static func is_accept(event: InputEvent) -> bool:
	return _is_press(event, JOY_BUTTON_A, "ui_accept")


static func is_back(event: InputEvent) -> bool:
	return _is_press(event, JOY_BUTTON_B, "ui_cancel")


static func _is_press(event: InputEvent, button: JoyButton, action: StringName) -> bool:
	if event is InputEventJoypadButton:
		return event.pressed and (event as InputEventJoypadButton).button_index == button
	return event is InputEventKey and event.pressed and event.is_action(action)


## What A or Enter does to a focused button.
static func press(button: BaseButton) -> void:
	if button.disabled:
		return
	if button.toggle_mode and not (button.button_group != null and button.button_pressed):
		button.button_pressed = not button.button_pressed
	button.pressed.emit()


@export var message: String
@export var cancel_text: String = Texts.t("common.cancel")
@export var ok_text: String = Texts.t("common.ok")

var subject: String
## Lines shown below the subject, such as one for each value that changes.
var details: PackedStringArray
## The theme variation of the confirming button.
var ok_variation: StringName
var presses := Presses.new()

@onready var _screen: Control = $Screen


func _ready() -> void:
	%Cancel.pressed.connect(dismiss)
	%OK.pressed.connect(_confirm)
	_screen.resized.connect(_fit)
	visibility_changed.connect(_fit)
	visibility_changed.connect(func() -> void:
		if not visible:
			presses.stop_repeating())
	$Screen/Dim.color = _size_color("dim")
	%Body.add_theme_constant_override("separation", _size("space_4"))
	%Buttons.add_theme_constant_override("separation", _size("space_3"))
	for button: Button in [%Cancel, %OK]:
		button.custom_minimum_size = Vector2(0, _size("touch"))


func _size(value: String) -> int:
	return _screen.get_theme_constant(value, "Couch")


func _size_color(value: String) -> Color:
	return _screen.get_theme_color(value, "Couch")


func popup_centered() -> void:
	%Message.text = message
	%Subject.text = subject
	%Subject.visible = not subject.is_empty()
	%Changes.text = "\n".join(details)
	%ChangeScroll.visible = not details.is_empty()
	%ChangeScroll.scroll_vertical = 0
	%OK.theme_type_variation = ok_variation
	%Cancel.text = cancel_text
	%OK.text = ok_text
	%Cancel.accessibility_name = cancel_text
	%OK.accessibility_name = ok_text
	# A press begun on what was asked before must not answer this.
	for button: Button in [%Cancel, %OK]:
		button.disabled = true
		button.disabled = false
	show()
	_fit()
	%Cancel.grab_focus()


func get_ok_button() -> Button:
	return %OK


func get_cancel_button() -> Button:
	return %Cancel


func dismiss() -> bool:
	if not visible:
		return false
	hide()
	cancelled.emit()
	return true


## One tilt of a stick: sideways to a button, up and down through a long list.
func tilt(way: Vector2i) -> void:
	if way.x != 0:
		(%Cancel if way.x < 0 else %OK).grab_focus()
	elif %ChangeScroll.visible:
		_scroll(way.y)


## Before the GUI, so that a button is not pressed by the release of its key.
func _input(event: InputEvent) -> void:
	# A stick is the owner's to follow: a tilt can outlast the dialog.
	if event is InputEventJoypadMotion:
		return
	if presses.released(self, event, visible) or not visible:
		return
	if is_back(event):
		presses.use(self, event)
		if not event.is_echo():
			dismiss()
	elif is_accept(event):
		presses.use(self, event)
		var focused := _screen.get_viewport().gui_get_focus_owner()
		if not event.is_echo() and focused in [%Cancel, %OK]:
			press(focused)
	elif %ChangeScroll.visible and (event.is_action_pressed("ui_up", true) or event.is_action_pressed("ui_down", true)):
		# The buttons are side by side, so up and down are free to read a long list.
		var way := Vector2i.UP if event.is_action_pressed("ui_up", true) else Vector2i.DOWN
		presses.use(self, event)
		presses.repeat(event, way)
		_scroll(way.y)


func _process(delta: float) -> void:
	var way := presses.due(delta)
	if way.y != 0:
		_scroll(way.y)


func _scroll(way: int) -> void:
	%ChangeScroll.scroll_vertical += way * _size("row")


func _notification(what: int) -> void:
	if what in AWAY:
		presses.clear()
	elif what == NOTIFICATION_WM_POSITION_CHANGED:
		_fit()


func _confirm() -> void:
	if not visible:
		return
	hide()
	confirmed.emit()


func _fit() -> void:
	if visible and is_node_ready():
		ScreenLayout.fit_phone(_screen, $Screen/SafeArea)
		_size_panel($Screen/SafeArea.size)


## Keeps the theme's width, and lets the lines scroll when they are too tall.
func _size_panel(area: Vector2) -> void:
	var margin := _size("space_4")
	%Panel.custom_minimum_size.x = minf(_size("dialog"), area.x - margin * 2)
	if not %ChangeScroll.visible:
		return
	var style: StyleBox = %Panel.get_theme_stylebox("panel")
	var width: float = %Panel.custom_minimum_size.x - style.get_minimum_size().x
	var others: float = style.get_minimum_size().y + _text_height(%Message, width) \
			+ %Buttons.get_combined_minimum_size().y + _size("space_4") * 2 + margin * 2
	%ChangeScroll.custom_minimum_size.y = clampf(_text_height(%Changes, width), 0.0,
			maxf(_size("touch"), area.y - others))


func _text_height(label: Label, width: float) -> float:
	var font := label.get_theme_font("font")
	var font_size := label.get_theme_font_size("font_size")
	var height := font.get_multiline_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, width, font_size).y
	var lines := roundi(height / font.get_height(font_size))
	return ceilf(height + maxi(lines - 1, 0) * label.get_theme_constant("line_spacing"))
