extends SceneTree
## Exercise the installed shell and renderer through their normal input path.

const Entry = preload("res://shell/session/entry.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")
var entry: Entry
var folder: String
var failed := false
var submissions := 0
var results: Array[Dictionary] = []


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if not value:
		failed = true
		printerr("FAIL ", label)


func shot(label: String) -> Image:
	await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	check("%dx%d" % [image.get_width(), image.get_height()] == folder.get_file(), label + " size")
	check(image.save_png(folder.path_join(label + ".png")) == OK, label + " screenshot")
	return image


func green(image: Image, x: int, y: int) -> bool:
	var size := Vector2(image.get_size())
	var scale := minf(size.x / 1920.0, size.y / 1080.0)
	var point := Vector2i(size / 2 + Vector2(x - 960, y - 540) * scale)
	var color := image.get_pixelv(point)
	return color.g > 0.8 and color.r < 0.2 and color.b < 0.2


func touch(at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.position = at
	event.pressed = pressed
	root.push_input(event, true)


func run() -> void:
	var args := OS.get_cmdline_user_args()
	folder = args[1]
	Saved.new(true).remember(args[0], "Movement fixture")
	entry = load("res://shell.tscn").instantiate()
	root.add_child(entry)
	entry.session_ready.connect(func(_host: Node, _offer: Dictionary) -> void:
		entry._attempt.receipt_sent.connect(func() -> void: submissions += 1)
		entry._attempt.action_result.connect(func(result: Dictionary) -> void: results.append(result))
		entry._attempt.closed.connect(func(reason: String, message: String) -> void:
			print("closed ", reason, " ", message)))
	if folder.get_file() != "1280x720":
		entry._hosts.mobile_controls = true
		entry._hosts.present("")
	var layers := entry.get_node("%Layers") as Control
	entry._hosts._saved.get_child(-1).get_child(0).pressed.emit()
	await layers.visibility_changed
	check(layers.visible, "optional features offered")
	await shot("offer")
	var features := entry.get_node("%Features") as ScrollContainer
	features.scroll_vertical = 10000
	await shot("offer-scrolled")
	entry.get_node("%JoinProfile").pressed.emit()
	await entry.session_ready
	var attempt := entry._attempt
	await attempt.submitted
	var profile := attempt.profile
	if profile == null:
		printerr("FAIL missing profile")
		quit(1)
		return
	while profile.active_ids.is_empty():
		await profile.updated
	check(profile.active_ids.size() == 1, "one resolved target")
	var picture: Dictionary = attempt.view.movement_picture()
	check(picture.get("sequence") == 1, "initial picture")
	check(not entry._panel.visible and not attempt.view._report_frame.is_valid(), "metrics initially off")
	var still := await shot("play")
	check(green(still, 960, 600) and not green(still, 960, 360), "host pose")

	var center := attempt.image.size / 2
	touch(center, true)
	await create_timer(0.22).timeout
	var peek := await shot("peek")
	check(green(peek, 960, 360) and not green(peek, 960, 600), "peek without another picture")
	touch(center, false)
	check(profile.capture.is_empty(), "peek released")
	await process_frame

	touch(center, true)
	var drag := InputEventScreenDrag.new()
	drag.relative = Vector2(480 * minf(attempt.image.size.x / 1920.0, attempt.image.size.y / 1080.0), 0)
	drag.position = center + drag.relative
	root.push_input(drag, true)
	var moved := await shot("drag")
	check(green(moved, 1440, 420) and not green(moved, 960, 480), "drag redraw")
	var hit: Dictionary = attempt.view.movement_pick(Vector2(1440, 420))
	check(hit.get("handle") == "target" and absf(hit.mapped[0] - 960) < 4 and absf(hit.mapped[1] - 540) < 4,
		"drawn center picks same target at original coordinates")
	touch(drag.position, false)
	var released := await shot("release")
	check(green(released, 960, 600) and not green(released, 1440, 420), "release returns host pose")
	check(profile.capture.is_empty() and attempt.view.movement_picture() == picture, "unchanged applied picture")
	check(not attempt.view._report_frame.is_valid(), "gestures without metrics")
	while attempt._pending > 0:
		await attempt.action_result
	check(results.size() >= 3 and results.all(func(r: Dictionary) -> bool: return r.outcome == "ok"),
		"ordered input outcomes")
	var before := results.size()
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(entry._panel.visible and attempt.view._report_frame.is_valid(), "settings open")
	await shot("settings")
	var scroll := entry._panel.get_node("%ProfileScroll") as ScrollContainer
	scroll.scroll_vertical = 10000
	await shot("settings-scrolled")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not entry._panel.visible and not attempt.view._report_frame.is_valid(), "settings close stops metrics")
	check(before == results.size() and attempt._pending == 0, "settings sent no input")
	check(submissions == 1, "redraw did not submit a new picture")
	entry._leave()
	await create_timer(0.3).timeout
	if not failed:
		print("MOVEMENT_OK")
	quit(1 if failed else 0)
