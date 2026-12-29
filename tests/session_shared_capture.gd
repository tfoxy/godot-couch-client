extends Node2D
## Move one visible control on every frame so a retained picture cannot pass.

var target := ColorRect.new()
var reader := Thread.new()


func _ready() -> void:
	var api := Engine.get_singleton("RenderStreamCapture")
	api.connect("capture_selected", _selected)
	var result: int = api.call("arm", {"GRC_CAPTURE_FRAMES": "1", "GRC_SHADER_POLICY": "parametersOnly"})
	if result != 0:
		push_error("Cannot arm capture: %d" % result)
		get_tree().quit(1)
		return
	await Signal(api, "armed")
	target.size = Vector2(400, 240)
	target.position = Vector2(0, 420)
	target.color = Color.GREEN
	add_child(target)
	await get_tree().process_frame
	if "--cost" in OS.get_cmdline_user_args():
		reader.start(_wait_for_stop)
	printerr("SHARED_READY")


func _process(_delta: float) -> void:
	target.position.x = fmod(target.position.x + 5.0, 1520.0)


func _selected(info: Dictionary) -> void:
	if info.seq == 1:
		printerr("SHARED_STREAM ", info.connection, " ", info.stream_id)


func _wait_for_stop() -> void:
	OS.read_string_from_stdin()
	_finish.call_deferred()


func _finish() -> void:
	# End each stream so the null receivers flush their own IDs and byte counts.
	reader.wait_to_finish()
	var api := Engine.get_singleton("RenderStreamCapture")
	var result: int = api.call("disarm")
	if result != 0:
		push_error("Cannot disarm capture: %d" % result)
		get_tree().quit(1)
		return
	await Signal(api, "disarmed")
	get_tree().quit()
