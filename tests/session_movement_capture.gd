extends Node2D
## The first successfully enqueued picture contains this one control. Keep
## the transport threads running while the next frame waits for the driver.

var target := ColorRect.new()
var selected := false


func _ready() -> void:
	var api := Engine.get_singleton("RenderStreamCapture")
	api.connect("capture_selected", _selected)
	var result: int = api.call("arm", {"GRC_CAPTURE_FRAMES": "1", "GRC_SHADER_POLICY": "parametersOnly"})
	if result != 0:
		push_error("Frame association unavailable: %d" % result)
		get_tree().quit(1)
		return
	await Signal(api, "armed")
	target.position = Vector2(760, 420)
	target.size = Vector2(400, 240)
	target.mouse_filter = Control.MOUSE_FILTER_STOP
	target.color = Color(0, 1, 0)
	add_child(target)
	await get_tree().process_frame
	printerr("MOVEMENT_READY")


func _selected(info: Dictionary) -> void:
	if selected:
		push_error("Another frame was selected")
		get_tree().quit(1)
		return
	selected = true
	printerr("MOVEMENT_PICTURE ", info.frame, " ", target.get_instance_id(), " ", info.seq)


func _process(_delta: float) -> void:
	if selected:
		# This fixture runs in its own process. Hold before the next capture,
		# outside the capture callback, and resume even on a driver failure.
		OS.read_buffer_from_stdin(1)
		set_process(false)
		get_tree().quit()
