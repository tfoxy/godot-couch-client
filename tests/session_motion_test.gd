extends SceneTree
## Render the settings page or play Scenewire's GPU particle recording through a session view.

const Entry = preload("res://shell/session/entry.gd")
const Scene = preload("res://shell/session/entry.tscn")
const View = preload("res://shell/session/view.gd")
# The continuous ring and one-shot cells in the fixture's 640 x 360 viewport.
const RING := Rect2i(430, 0, 210, 120)
const BURST := Rect2i(0, 120, 210, 120)

var entry: Entry
var view: View
var out: String
var passed := 0
var failed := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	out = args[0]
	entry = Scene.instantiate()
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry._hosts.dismiss()
	var host := Entry.SessionHost.new("https://game.example")
	entry.add_child(host)
	host.host_shaders = true
	view = host.create_view()
	var attempt := Entry.Attempt.new()
	attempt.host = host
	attempt.view = view
	attempt.allowed = true
	attempt.values = {"refreshRate": 60}
	entry._attempt = attempt
	entry._playing = true
	if args.size() == 1:
		await page()
	else:
		await replay(args[1])
	entry._panel.close()
	view.free()
	attempt.free()
	entry.free()
	print("Session motion: %d passed, %d failed" % [passed, failed])
	quit(int(failed != 0))


func page() -> void:
	entry._toggle_panel()
	var fields := entry._panel.get_node("%ProfileFields") as Entry.SessionPanel.Fields
	if "performance" in fields.pages():
		entry._panel.show_page("performance")
	fields.get_node("MovingBackground").focus_target().grab_focus()
	for frame: int in 4:
		await RenderingServer.frame_post_draw
	check(fields.page == "performance" or fields.get_child(0).get("text") == "Performance",
			"Performance tab or heading")
	for key: String in ["PictureResolution", "MovingEffects", "MovingParticles", "MovingBackground"]:
		var row := fields.get_node(key) as Control
		var scroll := entry._panel.get_node("%ProfileScroll") as Control
		check(row.is_visible_in_tree() and scroll.get_global_rect().encloses(row.get_global_rect()), key)
	await picture("performance-%dx%d" % [root.size.x, root.size.y])


func picture(label: String) -> Image:
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check(image.save_png(out.path_join(label + ".png")) == OK, label)
	return image


func foreground(image: Image, area: Rect2i) -> int:
	var clear := image.get_pixel(0, 0)
	var count := 0
	for y: int in range(area.position.y, area.end.y):
		for x: int in range(area.position.x, area.end.x):
			if image.get_pixel(x, y) != clear:
				count += 1
	return count


## Pause delivery at a transaction boundary. The GPU continues to draw.
func pause_at(frame: int) -> void:
	view.set_process(true)
	while view._last_applied_frame < frame and not view._finished:
		await RenderingServer.frame_post_draw
	view.set_process(false)
	check(view._last_applied_frame == frame, "replay reached frame %d" % frame)


func replay(capture: String) -> void:
	view.expected_presentation = root.size
	view._receiver_args["RS_RECEIVER_RECORDING"] = capture.path_join("recording-patch.rs2")
	view._receiver_args["RS_RECEIVER_STORE_DIR"] = capture.path_join("store")
	var attempt := entry._attempt
	entry.add_child(attempt)
	entry.move_child(attempt, 0)
	attempt.set_process(false)
	attempt._add_picture()
	attempt._viewport.add_child(view)
	await pause_at(4)
	await create_timer(0.5).timeout
	var live := await picture("live")
	await create_timer(0.5).timeout
	var later := await picture("later")
	check(live.get_region(RING).get_data() != later.get_region(RING).get_data(), "ring initially moves")
	for index: int in [1, 2, 0]:
		entry._toggle_panel()
		var row := entry._panel.get_node("%ProfileFields/PictureResolution") as Entry.SessionPanel.Fields.Row
		row._buttons[index].pressed.emit()
		entry._toggle_panel()
		entry._button.hide()
		await RenderingServer.frame_post_draw
		var scale: float = Entry.PlayerSettings.PICTURE_RESOLUTIONS[index]
		var expected := Vector2i(640 * scale, 360 * scale)
		var backing := attempt._viewport.get_texture().get_image()
		check(backing.get_size() == expected and view.backing_scale == scale,
			"the live picture is drawn at %s: %s pixels" % [scale, backing.get_size()])
		var ring_area := Rect2i(Vector2(RING.position) * scale, Vector2(RING.size) * scale)
		check(foreground(backing, ring_area) > 0, "particles remain drawn at resolution %s" % scale)
		await picture("picture-%d" % roundi(scale * 100))
	entry._toggle_panel()
	var particles := entry._panel.get_node("%ProfileFields/MovingParticles").control as Button
	particles.button_pressed = false
	entry._toggle_panel()
	entry._button.hide()
	await pause_at(21)
	var burst := await picture("burst")
	# A full second of lifetime. Expiry is processed at the next apply.
	await create_timer(1.1).timeout
	var held := await picture("held")
	await pause_at(22)
	var expired := await picture("expired")
	var ring := burst.get_region(RING).get_data()
	var before := foreground(burst, BURST)
	var after := foreground(expired, BURST)
	print("Foreground pixels in ring: ", foreground(burst, RING), ", burst: ", before, ", expired: ", after)
	check(foreground(burst, RING) > 0 and ring == held.get_region(RING).get_data()
			and ring == expired.get_region(RING).get_data(), "lasting particles stay visible and still")
	check(before > 0 and burst.get_region(BURST).get_data() == held.get_region(BURST).get_data()
			and after == 0, "the held burst disappears on the first apply after its lifetime")
