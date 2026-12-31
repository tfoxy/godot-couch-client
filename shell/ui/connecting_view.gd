extends Control

const Texts = preload("res://shell/ui/texts.gd")

signal cancelled
## Gamepad B, for an owner whose Back leaves a connection.
signal back_requested

const ScreenLayout = preload("screen_layout.gd")
const Prompt = preload("confirm_dialog.gd")


## Gamepad A and B for a screen before a session. The engine's own focus moves
## follow the directions.
class Gamepad:
	const MOVES: Array[StringName] = [&"ui_left", &"ui_right", &"ui_up", &"ui_down"]

	var presses := Prompt.Presses.new()

	## Call from `_input`; true when the event is used up. A press that finds no
	## focus on the screen only takes `fallback`, which gives the screen one.
	func take(screen: CanvasItem, event: InputEvent, back: Callable, fallback: Callable) -> bool:
		var listening: bool = screen.is_visible_in_tree()
		if presses.released(screen, event, listening):
			return true
		if not listening or not (event is InputEventJoypadButton or event is InputEventJoypadMotion) \
				or not event.is_pressed():
			return false
		var focused: Control = screen.get_viewport().gui_get_focus_owner()
		var inside: bool = focused != null and screen.is_ancestor_of(focused)
		var button: int = (event as InputEventJoypadButton).button_index if event is InputEventJoypadButton else -1
		if button == JOY_BUTTON_B:
			presses.use(screen, event)
			back.call()
		elif button == JOY_BUTTON_A:
			presses.use(screen, event)
			if not inside:
				fallback.call()
			elif focused is BaseButton:
				Prompt.press(focused as BaseButton)
			elif focused is LineEdit:
				(focused as LineEdit).edit()
		elif not inside and MOVES.any(func(move: StringName) -> bool: return event.is_action_pressed(move)):
			presses.use(screen, event)
			fallback.call()
		else:
			return false
		return true

	## True while a B this screen used is still held, which may also arrive as Back.
	func holds_back_button() -> bool:
		return presses.holds_button(JOY_BUTTON_B)


var gamepad := Gamepad.new()
var _covered: bool = false

@onready var _area: Control = $SafeArea
@onready var _message: Label = %Message


func _ready() -> void:
	_style()
	_message.minimum_size_changed.connect(_fit_message)
	_fit_message()
	%Cancel.pressed.connect(func() -> void: cancelled.emit())
	resized.connect(_fit)
	_fit()


func _notification(what: int) -> void:
	if what in Prompt.AWAY:
		gamepad.presses.clear()
	elif is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func present(host_name: String) -> void:
	_message.text = Texts.t("hosts.connecting_to", {"host": ScreenLayout.display_text(host_name)})
	show()
	_fit()
	if not _covered:
		%Cancel.grab_focus()


## While another screen is over this one, nothing here takes focus or input.
func cover(covered: bool) -> void:
	_covered = covered
	focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED if covered else Control.FOCUS_BEHAVIOR_INHERITED
	if not covered and is_visible_in_tree():
		%Cancel.grab_focus()


func _input(event: InputEvent) -> void:
	if _covered:
		gamepad.presses.released(self, event, false)
	else:
		gamepad.take(self, event, back_requested.emit, %Cancel.grab_focus)


func _fit() -> void:
	ScreenLayout.fit_phone(self, _area)


## The theme gives colours and text sizes; the lengths it has no style for are set here.
func _style() -> void:
	$Background.color = get_theme_color("ground", "Couch")
	for margin: String in ["margin_left", "margin_right"]:
		$SafeArea/Margin.add_theme_constant_override(margin, _size("space_6"))
	$SafeArea/Margin/Center.add_theme_constant_override("separation", _size("space_4"))
	%Cancel.custom_minimum_size = Vector2(_size("touch") * 2, _size("touch"))


## The line clips what is longer than it, so it follows the height of its text.
func _fit_message() -> void:
	_message.get_parent().custom_minimum_size.y = _message.get_combined_minimum_size().y


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


func report(text: String) -> void:
	_message.text = ScreenLayout.display_text(text)


func _enter_tree() -> void:
	Texts.localize_scene(self)
