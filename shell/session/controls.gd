extends RefCounted
## Track only forwarded edges. Shell shortcuts, repeated keys and unmatched releases
## must never manufacture an action after focus or access returns.

const KEYS := {
	KEY_SPACE: "Space", KEY_ENTER: "Enter", KEY_TAB: "Tab", KEY_BACKSPACE: "Backspace",
	KEY_DELETE: "Delete", KEY_INSERT: "Insert", KEY_HOME: "Home", KEY_END: "End",
	KEY_PAGEUP: "PageUp", KEY_PAGEDOWN: "PageDown", KEY_UP: "ArrowUp", KEY_DOWN: "ArrowDown",
	KEY_LEFT: "ArrowLeft", KEY_RIGHT: "ArrowRight", KEY_MINUS: "Minus", KEY_EQUAL: "Equal",
	KEY_BRACKETLEFT: "BracketLeft", KEY_BRACKETRIGHT: "BracketRight", KEY_COMMA: "Comma",
	KEY_PERIOD: "Period", KEY_SLASH: "Slash", KEY_BACKSLASH: "Backslash", KEY_SEMICOLON: "Semicolon",
	KEY_APOSTROPHE: "Quote", KEY_QUOTELEFT: "Backquote", KEY_KP_ENTER: "NumpadEnter",
}
const MODIFIERS := {KEY_SHIFT: "Shift", KEY_CTRL: "Control", KEY_ALT: "Alt", KEY_META: "Meta"}
const PAD := {
	JOY_BUTTON_A: "faceSouth", JOY_BUTTON_B: "faceEast", JOY_BUTTON_X: "faceWest", JOY_BUTTON_Y: "faceNorth",
	JOY_BUTTON_DPAD_UP: "dpadUp", JOY_BUTTON_DPAD_DOWN: "dpadDown",
	JOY_BUTTON_DPAD_LEFT: "dpadLeft", JOY_BUTTON_DPAD_RIGHT: "dpadRight",
	JOY_BUTTON_LEFT_SHOULDER: "leftBumper", JOY_BUTTON_RIGHT_SHOULDER: "rightBumper",
	JOY_BUTTON_START: "start", JOY_BUTTON_BACK: "select", JOY_BUTTON_LEFT_STICK: "stickPress",
	JOY_BUTTON_RIGHT_STICK: "rightStickPress",
}
const AXES := {
	JOY_AXIS_LEFT_X: ["stickLeft", "stickRight"],
	JOY_AXIS_LEFT_Y: ["stickUp", "stickDown"],
	JOY_AXIS_RIGHT_X: ["rightStickLeft", "rightStickRight"],
	JOY_AXIS_RIGHT_Y: ["rightStickUp", "rightStickDown"],
	JOY_AXIS_TRIGGER_LEFT: ["", "leftTrigger"],
	JOY_AXIS_TRIGGER_RIGHT: ["", "rightTrigger"],
}
const BUTTONS := {MOUSE_BUTTON_LEFT: "left", MOUSE_BUTTON_RIGHT: "right", MOUSE_BUTTON_MIDDLE: "middle"}

var held := {}
var _pad_devices: Dictionary[String, int] = {}
var _finger := -1


static func physical(event: InputEventKey) -> String:
	var code := event.physical_keycode if event.physical_keycode else event.keycode
	if code >= KEY_A and code <= KEY_Z:
		return "Key" + String.chr(code)
	if code >= KEY_0 and code <= KEY_9:
		return "Digit" + String.chr(code)
	if code >= KEY_F1 and code <= KEY_F24:
		return "F%d" % (code - KEY_F1 + 1)
	if MODIFIERS.has(code):
		return MODIFIERS[code] + ("Right" if event.location == KEY_LOCATION_RIGHT else "Left")
	return KEYS.get(code, "")


func release_all() -> Array:
	var releases := held.values()
	held.clear()
	_pad_devices.clear()
	_finger = -1
	return releases


func release_pad(device: int) -> Array[Dictionary]:
	var releases: Array[Dictionary] = []
	for id: String in _pad_devices.keys():
		if _pad_devices[id] == device:
			releases.append(held[id])
			held.erase(id)
			_pad_devices.erase(id)
	return releases


func _edge(id: String, action: Dictionary, pressed: bool) -> Dictionary:
	if id.is_empty() or held.has(id) == pressed:
		return {}
	action.pressed = pressed
	if pressed:
		held[id] = action.merged({"pressed": false}, true)
	else:
		held.erase(id)
	return action


func _pad_edge(id: String, pressed: bool, device: int) -> Dictionary:
	var action := _edge(id, {"kind": "pad", "input": id}, pressed)
	if not action.is_empty():
		if pressed:
			_pad_devices[id] = device
		else:
			_pad_devices.erase(id)
	return action


func axis_edges(event: InputEventJoypadMotion) -> Array[Dictionary]:
	var edges: Array[Dictionary] = []
	if not AXES.has(event.axis):
		return edges
	# Release before pressing the opposite direction, even for one large jump.
	var names: Array = AXES[event.axis]
	for index: int in 2:
		var id: String = names[index]
		var value := event.axis_value * (1 if index else -1)
		if held.has(id) and value <= 0.35:
			edges.append(_pad_edge(id, false, event.device))
	var next: String = names[1 if event.axis_value > 0 else 0]
	if absf(event.axis_value) >= 0.55 and not next.is_empty() and not held.has(next):
		edges.append(_pad_edge(next, true, event.device))
	return edges


func translate(event: InputEvent, image: Rect2, content: Rect2) -> Dictionary:
	if event is InputEventKey:
		if event.echo:
			return {}
		var key := physical(event)
		return _edge(key, {"kind": "key", "key": key}, event.pressed)
	if event is InputEventJoypadButton:
		var pad: String = PAD.get(event.button_index, "")
		return _pad_edge(pad, event.pressed, event.device)
	if event.device == InputEvent.DEVICE_ID_EMULATION or not image.has_area():
		return {}
	var button := ""
	var pressed := false
	if event is InputEventScreenTouch:
		if event.pressed:
			if _finger != -1 or not image.has_point(event.position) or held.has("left"):
				return {}
			_finger = event.index
		elif event.index != _finger:
			return {}
		else:
			_finger = -1
		button = "left"
		pressed = event.pressed
	elif event is InputEventScreenDrag:
		if event.index != _finger:
			return {}
	elif event is InputEventMouse:
		if _finger != -1:
			return {}
		if event is InputEventMouseButton:
			pressed = event.pressed
			button = BUTTONS.get(event.button_index, "")
			if button.is_empty() and (not pressed or event.button_index not in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]):
				return {}
	else:
		return {}
	if not image.has_point(event.position):
		# Balance a drag that ended in the bars at its last valid position.
		if not pressed and held.has(button):
			return _edge(button, held[button], false)
		return {}
	var point: Vector2 = content.position + (event.position - image.position) * content.size / image.size
	var action := {"x": point.x, "y": point.y}
	# The mark follows how Godot reports the contact: a pen it reports as a touch is
	# marked, and one it reports as a mouse, as on Android, is not. A held press
	# keeps the mark, so the release that balances it has it too.
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		action.pointer = "touch"
	if not button.is_empty():
		action.merge({"kind": "button", "button": button})
		return _edge(button, action, pressed)
	if event is InputEventMouseButton:
		action.merge({"kind": "wheel", "ticks": 1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1})
	else:
		action.kind = "move"
		for id: String in BUTTONS.values():
			if held.has(id):
				held[id].merge({"x": point.x, "y": point.y}, true)
	return action
