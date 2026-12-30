extends Node2D
## Move one visible control on every frame so a retained picture cannot pass.

var target := ColorRect.new()
var item: ColorRect
var reader := Thread.new()


func _ready() -> void:
	# The sound probe needs a live scene tree and a full process frame
	# before capture. Load here, after autoloads and before processing.
	if OS.get_environment("GRC_AUDIO") == "sample":
		get_node("/root/GrcLoader").set_process(false)
		var status := GDExtensionManager.load_extension(OS.get_environment("GRC_EXTENSION"))
		if status != GDExtensionManager.LOAD_STATUS_OK:
			push_error("Cannot load capture: %d" % status)
			get_tree().quit(1)
			return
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
	if "--joint" in OS.get_cmdline_user_args():
		# The host describes a stationary control. Move an independent marker.
		target.position.y = 0
		item = ColorRect.new()
		item.size = Vector2(400, 240)
		item.position = Vector2(760, 420)
		add_child(item)
	if OS.get_environment("GRC_AUDIO") == "sample":
		_play_tone()
	await get_tree().process_frame
	if "--cost" in OS.get_cmdline_user_args():
		reader.start(_wait_for_stop)
	printerr("SHARED_READY")


## A continuous 1 kHz sample so a late listener can hear the same voice.
func _play_tone() -> void:
	var wave := AudioStreamWAV.new()
	wave.format = AudioStreamWAV.FORMAT_16_BITS
	wave.mix_rate = 48000
	wave.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wave.loop_end = 48000
	var data := PackedByteArray()
	data.resize(2 * wave.loop_end)
	for i: int in wave.loop_end:
		data.encode_s16(2 * i, roundi(8192 * sin(TAU * i / 48.0)))
	wave.data = data
	var player := AudioStreamPlayer.new()
	player.stream = wave
	player.playback_type = AudioServer.PLAYBACK_TYPE_SAMPLE
	add_child(player)
	player.play()


func _process(_delta: float) -> void:
	target.position.x = fmod(target.position.x + 5.0, 1520.0)


func _selected(info: Dictionary) -> void:
	if info.seq == 1:
		printerr("SHARED_STREAM ", info.connection, " ", info.stream_id)
		if item != null:
			printerr("JOINT_PICTURE ", info.frame, " ", item.get_instance_id(), " ", info.stream_id)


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
