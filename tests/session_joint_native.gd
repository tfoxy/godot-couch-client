extends "res://session_shared_native.gd"
## Drive the installed shell through its viewport and settings panel.

const Choices = preload("res://shell/storage/player_choices.gd")
const RATE := "refresh_rate"
var layer: String
var game_id: String
var output := AudioEffectCapture.new()


func _command(command: String) -> void:
	var parts := command.split(" ")
	if command.begins_with("join "):
		layer = parts[1]
		entry._hosts.settings.session_name = ""
		entry._hosts.settings.auto_join = false
		entry._hosts.settings.extra_controls = layer != "C"
		entry._hosts.settings.local_prediction = layer == "A"
		entry._hosts.settings.sound = parts.has("sound")
		if entry._hosts.settings.sound:
			output.buffer_length = 2.0
			AudioServer.add_bus_effect(0, output)
		entry._connect_host(OS.get_cmdline_user_args()[0], "Joint session")
		var player := entry._selection.player
		await player.focus_entered
		player.text = "Alex"
		player.text_changed.emit(player.text)
		await process_frame
		if parts.has("stored"):
			Choices.remember(entry._offer.gameId, {RATE: 45}, [RATE])
		if entry._offer.selected != layer:
			_fail("Layer %s unavailable" % layer)
			return
		entry._selection.get_node("%Join").pressed.emit()
	elif parts[0] in ["tap", "down", "move"]:
		var point := Vector2(parts[1].to_int(), parts[2].to_int())
		if parts[0] == "move":
			var drag := InputEventScreenDrag.new()
			drag.position = point
			drag.relative = Vector2(80, 0)
			root.push_input(drag, true)
		else:
			_touch(point, true)
			if parts[0] == "tap":
				await process_frame
				_touch(point, false)
	elif command == "disconnect":
		# Drop the actual control socket without sending a leave or choosing Join again.
		entry._attempt._peer.close(-1)
	elif parts[0] in ["set-rate", "rate"]:
		await _rate(parts[0] == "set-rate", parts[1].to_int())
	elif command == "mute":
		entry._toggle_panel()
		entry._panel.show_page("sound")
		var switch := entry._panel.get_node("%ProfileFields").get_node("Sound").get("control") as Button
		switch.button_pressed = false
		await create_timer(0.5).timeout
		print("JOINT_MUTED")
	elif command == "measure":
		await _measure()
	else:
		super._command(command)


func _touch(point: Vector2, pressed: bool) -> void:
	var touch := InputEventScreenTouch.new()
	touch.position = point
	touch.pressed = pressed
	root.push_input(touch, true)


func _rate(change: bool, expected: int) -> void:
	if not entry._panel.visible:
		entry._toggle_panel()
	var fields := entry._panel.get_node("%ProfileFields")
	var found: Dictionary = fields.get("_settings")[RATE]
	entry._panel.show_page(found.row.group)
	var slider: HSlider = found.row._slider
	if not slider.is_visible_in_tree():
		_fail("The frame limit is hidden")
		return
	var definition: Dictionary = found.definition
	if change:
		slider.value = roundf((expected - definition.min) / definition.step)
		found.row.commit()
		if entry._panel.confirmation.visible:
			entry._panel.confirmation.get_ok_button().pressed.emit()
	for frame: int in 150:
		await process_frame
		if entry._attempt.values.get(RATE) == expected:
			break
	var shown := roundi(definition.min + slider.value * definition.step)
	var stored: Variant = Choices.load_game(game_id)
	print("JOINT_RATE ", entry._attempt.values.get(RATE), " ", shown, " ",
			stored.get(RATE, -1) if stored != null else -1)


## Measure fresh output, including silence from a muted track. Take the median
## amplitude of the capture's 1 kHz tone in 20 ms windows.
func _measure() -> void:
	output.clear_buffer()
	var frames := PackedVector2Array()
	var end := Time.get_ticks_msec() + 1000
	while Time.get_ticks_msec() < end:
		await process_frame
		frames.append_array(output.get_buffer(output.get_frames_available()))
	var rate := AudioServer.get_mix_rate()
	var window := int(rate / 50)
	var levels: Array[float] = []
	for start: int in range(0, frames.size() - window + 1, window):
		var sum := Vector2.ZERO
		for i: int in window:
			sum += Vector2.from_angle(TAU * 1000 * i / rate) * frames[start + i].x
		levels.append(2.0 * sum.length() / window)
	if levels.size() < 25:
		_fail("Too few mixed samples: %d" % frames.size())
		return
	levels.sort()
	print("JOINT_TONE ", levels[levels.size() / 2], " ", levels[-1], " ", frames.size())


func _session(_host: Node, offer: Dictionary) -> void:
	game_id = offer.get("gameId", "")
	if offer.selected != layer:
		_fail("Expected %s, joined %s" % [layer, offer.selected])
		return
	if layer == "A" and offer.available[2].sha256 != OS.get_environment("SESSION_PREDICTOR_DIGEST"):
		_fail("Joined with a different predictor")
		return
	entry._attempt.downgraded.connect(func() -> void: _fail("Lost profile"))
	entry._attempt.prediction_disabled.connect(func() -> void: _fail("Lost prediction"))
	await entry._attempt.submitted
	print("JOINT_PLAYING ", layer, " ", entry._attempt.view._stream_id)


func _fail(message: String) -> void:
	push_error(message)
	quit(1)
