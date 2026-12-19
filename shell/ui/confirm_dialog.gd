extends CanvasLayer

## Asks for confirmation. A CanvasLayer keeps the prompt above a pack's stream and
## out of the canvas transform a pack may adopt; the panel scales like the shell's screens.

signal confirmed
signal cancelled

const ScreenLayout = preload("screen_layout.gd")

@export var message: String
@export var cancel_text: String = "Cancel"
@export var ok_text: String = "OK"

var subject: String

@onready var _screen: Control = $Screen


func _ready() -> void:
	%Cancel.pressed.connect(dismiss)
	%OK.pressed.connect(_confirm)
	_screen.resized.connect(_fit)
	visibility_changed.connect(_fit)


func popup_centered() -> void:
	%Message.text = message
	%Subject.text = subject
	%Subject.visible = not subject.is_empty()
	%Cancel.text = cancel_text
	%OK.text = ok_text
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


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		dismiss()


func _confirm() -> void:
	if not visible:
		return
	hide()
	confirmed.emit()


func _fit() -> void:
	if visible and is_node_ready():
		ScreenLayout.fit_phone(_screen, $Screen/SafeArea)
