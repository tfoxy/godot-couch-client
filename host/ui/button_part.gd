extends RefCounted
## Adapter for the two forms of button supplied by a consuming mod.

signal state_changed

var control: Control
var builtin := false
var _made: Dictionary = {}
var _handler: Callable
var _enabled := true
var _last_frame := -1


func _init(made: Variant, caption: String) -> void:
	if made is BaseButton:
		control = made
	elif made is Dictionary and made.get("control") is Control \
			and made.get("on_pressed") is Callable and made.get("set_state") is Callable:
		_made = made
		control = made.control
	else:
		var button := Button.new()
		button.text = caption
		button.clip_text = true
		control = button
		builtin = true
	control.focus_mode = Control.FOCUS_ALL
	control.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


func connect_pressed(handler: Callable) -> void:
	_handler = handler
	if _made.is_empty():
		(control as BaseButton).pressed.connect(activate)
	else:
		(_made.on_pressed as Callable).call(activate)


func set_state(disabled: bool, busy: bool, caption: String) -> void:
	var was_enabled := _enabled
	_enabled = not disabled and not busy
	# Transfer focus while the old control can still give it up to a dialog successor.
	if was_enabled and not _enabled:
		state_changed.emit()
	if _made.is_empty():
		var button := control as BaseButton
		button.disabled = not _enabled
		if "text" in button:
			button.set("text", caption)
	else:
		(_made.set_state as Callable).call({"disabled": disabled, "busy": busy, "text": caption})

	if not was_enabled and _enabled:
		state_changed.emit()


func enabled() -> bool:
	return _enabled and (not control is BaseButton or not (control as BaseButton).disabled)


## Also used by the dialog's accept path for the game's own input.
func activate() -> void:
	if not enabled() or not control.is_visible_in_tree() or not _handler.is_valid():
		return
	var frame := Engine.get_process_frames()
	if frame == _last_frame:
		return
	var previous_frame := _last_frame
	_last_frame = frame
	# A suppressed native release must not consume the next independent press.
	if not _handler.call():
		_last_frame = previous_frame
