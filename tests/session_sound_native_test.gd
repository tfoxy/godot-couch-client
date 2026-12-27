extends SceneTree
## The staged app against Scenewire's live host: its synthetic lane tone in Godot's
## output while Sound is on, silence after off, and the picture without sound when the
## UDP port is closed. Saves pictures of the panel.

const Entry = preload("res://shell/session/entry.gd")
const Sound = preload("res://shell/session/sound.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")

## The synthetic source's lane tone and its peak, -12 dBFS.
const LANE_HZ := 1031.25
const PEAK := 8231.0 / 32768.0
## Below this peak (-60 dBFS) the tone is not there.
const SILENT := 0.001

var entry: Entry
var passed := 0
var folder: String
var capture := AudioEffectCapture.new()


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if not ok:
		print("FAIL ", label)
		quit(1)
		return
	passed += 1
	print("pass ", label)


func wait(seconds: float) -> void:
	await create_timer(seconds).timeout


func until(condition: Callable, label: String, seconds := 10.0) -> void:
	var end := Time.get_ticks_msec() + int(seconds * 1000)
	while not condition.call() and Time.get_ticks_msec() < end:
		await process_frame
	check(condition.call(), label)


## The tone's amplitude in every 20 ms of what the app plays for `seconds`.
func levels(seconds: float) -> Array[float]:
	capture.clear_buffer()
	var frames := PackedVector2Array()
	var end := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < end:
		await process_frame
		frames.append_array(capture.get_buffer(capture.get_frames_available()))
	var rate := AudioServer.get_mix_rate()
	var window := int(rate / 50)
	var step := TAU * LANE_HZ / rate
	var found: Array[float] = []
	for from: int in range(0, frames.size() - window + 1, window):
		var sum := Vector2.ZERO
		var weights := 0.0
		for i: int in window:
			var weight := 0.5 - 0.5 * cos(TAU * i / window)
			sum += Vector2.from_angle(step * i) * (weight * frames[from + i].x)
			weights += weight
		found.append(2.0 * sum.length() / weights)
	check(found.size() > seconds * 25, "%d windows of the output heard" % found.size())
	found.sort()
	return found


func heard(volume: float, label: String) -> void:
	var found := await levels(1.5)
	var median: float = found[found.size() / 2]
	var off := 20 * log(median / (PEAK * volume)) / log(10)
	check(absf(off) <= 1.5, "%s: the tone at %.2f dB from expected (amplitude %.4f)" % [label, off, median])


func silent(label: String) -> void:
	var found := await levels(1.0)
	check(found[-1] < SILENT, "%s: no tone (loudest %.6f)" % [label, found[-1]])


## A picture of the panel with the Sound row selected, so that its help shows.
func shot(label: String) -> void:
	row("Sound").control.grab_focus()
	await wait(0.2)
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check(image.get_size() == root.size and image.save_png(folder.path_join(label + ".png")) == OK,
			label + " picture")


func sound() -> Sound:
	return entry._attempt.sound


func row(name: String) -> Control:
	return entry._panel.get_node("%ProfileFields").get_node(name)


func line() -> String:
	var label := entry._panel.get_node("%Transport") as Label
	return label.text if label.visible else ""


## The attempt's audio players: none before a track exists, then one.
func players() -> int:
	return sound().find_children("*", "AudioStreamPlayer", true, false).size()


func run() -> void:
	var args := OS.get_cmdline_user_args()
	var address: String = args[0]
	folder = args[1]
	var closed := args[2] == "closed"
	var port := args[3].to_int()
	capture.buffer_length = 4.0
	AudioServer.add_bus_effect(0, capture)
	Saved.new(true).remember(address, "Sound fixture")
	entry = load("res://shell.tscn").instantiate()
	root.add_child(entry)
	entry._hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await until(func() -> bool: return entry.get_node("%Layers").visible, "the local join is offered")
	entry.get_node("%JoinStream").pressed.emit()
	await until(func() -> bool: return entry._playing, "playing")
	var live := entry._attempt.view.live_client()
	check(live.connect_outcome == "open" and live.use_web_transport == not closed,
			"the picture is %s" % ("over the relay" if closed else "over WebTransport"))
	entry._toggle_panel()
	await until(func() -> bool: return entry._panel.visible, "the panel opens")
	await wait(0.3)
	var switch: Button = row("Sound").control
	var slider: HSlider = row("SoundVolume")._slider
	var note := line()
	check(not switch.button_pressed and not slider.editable and players() == 0, "off at first")
	await silent("off at first")
	await shot("off")
	switch.button_pressed = true
	if closed:
		var why := "UDP port %d did not answer. Using the unencrypted connection." % port
		check(note == why and line() == why + "\n" + Sound.NO_UDP, "the reason beside the note: %s" % line())
		check(row("Sound").help == Sound.NO_UDP, "and as the switch's help")
		await silent("with the UDP port closed")
		check(players() == 0 and sound().get_child_count() == 0, "no track is made")
		check(entry._playing and not entry._attempt._done, "the picture plays on")
		await shot("reason")
	else:
		await until(func() -> bool: return players() == 1, "the track opens")
		await wait(1.5)
		check(line() == note, "no reason: %s" % line())
		await heard(1.0, "on")
		await shot("on")
		slider.value = 10
		row("SoundVolume").commit()
		await wait(0.5)
		await heard(0.5, "volume 50")
		slider.value = 20
		row("SoundVolume").commit()
		switch.button_pressed = false
		await wait(0.5)
		await silent("after off")
		switch.button_pressed = true
		await wait(1.5)
		await heard(1.0, "on again")
		print("fixture unavailable")
		await until(func() -> bool: return line().ends_with(Sound.UNAVAILABLE), "the host's reason is shown")
		await wait(0.5)
		await silent("unavailable")
		await shot("reason")
	entry._panel.get_node("%Resume").pressed.emit()
	entry._leave()
	# Time for the network threads to send their close before this process ends.
	await wait(0.5)
	print("Sound check passed ", passed)
	quit()
