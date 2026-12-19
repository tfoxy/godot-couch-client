extends CanvasLayer

## Asks whether to leave the running session. A CanvasLayer keeps the prompt above a pack's stream and
## out of the canvas transform a pack may adopt; the panel scales like the shell's screens.

signal confirmed

const ScreenLayout = preload("screen_layout.gd")

@onready var _screen: Control = $Screen


func _ready() -> void:
	%Stay.pressed.connect(hide)
	%Leave.pressed.connect(_confirm)
	_screen.resized.connect(_fit)
	visibility_changed.connect(_fit)


func popup_centered() -> void:
	show()
	_fit()
	%Stay.grab_focus()


func get_ok_button() -> Button:
	return %Leave


func get_cancel_button() -> Button:
	return %Stay


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		hide()


func _confirm() -> void:
	hide()
	confirmed.emit()


func _fit() -> void:
	if visible and is_node_ready():
		ScreenLayout.fit_phone(_screen, $Screen/SafeArea)
