extends SceneTree
## The camera wrapper against a fake camera.

const Camera = preload("res://shell/scan/camera.gd")
const Device = preload("res://shell/scan/device.gd")

const FORMATS: Array = [
	{"width": 640, "height": 480, "format": "YUV_420_888"},
	{"width": 1920, "height": 1080, "format": "YUV_420_888"},
	{"width": 1280, "height": 720, "format": "RGBA_8888"},
	{"width": 1024, "height": 768, "format": "YUV_420_888"},
	{"width": 1280, "height": 720, "format": "YUV_420_888"},
	{"width": 1200, "height": 720, "format": "YUV_420_888"},
]


class FakeDevice extends Device:
	var present := true
	var granted := false
	var has_camera := true
	var list: Array = []
	var chosen := -1
	var active := false
	var activations: Array[int] = []
	var requests := 0
	## Sizes that come out with row padding, as a wrong size.
	var skewed: Array[Vector2i] = []
	var refuses_to_start := false
	var turn := Transform2D.IDENTITY
	var has_settings := true
	var settings_opened := 0
	var vibrations := 0

	func supported() -> bool:
		return present

	func request_permission() -> bool:
		requests += 1
		return granted

	func acquire() -> bool:
		return has_camera

	func formats() -> Array:
		return list

	func set_format(index: int) -> bool:
		if active:
			return false
		chosen = index
		return true

	func set_active(on: bool) -> bool:
		active = on and not refuses_to_start
		if active:
			activations.append(chosen)
		return active

	func size() -> Vector2i:
		return Vector2i(list[chosen].width, list[chosen].height)

	func luma_image() -> Image:
		var image_size := size()
		if image_size in skewed:
			image_size.x -= 16
		var image := Image.create_empty(image_size.x, image_size.y, false, Image.FORMAT_RGBA8)
		image.fill(Color8(77, 1, 2))
		return image

	func texture(_which: CameraServer.FeedImage) -> Texture2D:
		return ImageTexture.create_from_image(Image.create_empty(4, 4, false, Image.FORMAT_R8))

	func transform() -> Transform2D:
		return turn

	func permission_granted() -> bool:
		return granted

	func can_open_settings() -> bool:
		return has_settings

	func open_settings() -> void:
		settings_opened += 1

	func vibrate() -> void:
		vibrations += 1

	## Frames arrive only while the camera is active.
	func deliver(count := 1) -> void:
		for index in count:
			if active:
				frame_arrived.emit()


var passed := 0
var failed := 0
var cameras: Array[Camera] = []
var events: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func setup(granted := true) -> Array:
	events.clear()
	var device := FakeDevice.new()
	device.granted = granted
	device.list = FORMATS.duplicate(true)
	var camera := Camera.new()
	camera.device = device
	camera.opened.connect(func() -> void: events.append("opened"))
	camera.denied.connect(func() -> void: events.append("denied"))
	camera.failed.connect(func() -> void: events.append("failed"))
	root.add_child(camera)
	# Time passes only through advance().
	camera.set_process(false)
	cameras.append(camera)
	return [camera, device]


## Activates the pending format and shows one frame.
func show_picture(camera: Camera, device: FakeDevice) -> void:
	camera.advance(0.0)
	device.deliver()


func run() -> void:
	check_choice()
	check_granted()
	check_permission()
	check_formats()
	check_silent_feed()
	check_pause()
	check_stopped()
	check_close()
	for camera in cameras:
		camera.free()
	print("Scan camera: %d passed, %d failed" % [passed, failed])
	quit(0 if failed == 0 else 1)


func check_choice() -> void:
	# The smallest from 1024 to 1280 wide, then wider, then narrower. Not RGBA, not a width of 1200.
	check(Camera.choose(FORMATS) == [3, 4, 1, 0], "order of the formats: %s" % str(Camera.choose(FORMATS)))
	var offered: Array = []
	for size: Vector2i in [Vector2i(640, 480), Vector2i(320, 240), Vector2i(1600, 1200),
			Vector2i(1280, 960), Vector2i(1280, 720), Vector2i(1920, 1080)]:
		offered.append({"width": size.x, "height": size.y, "format": "YUV_420_888"})
	check(Camera.choose(offered) == [4, 3, 2, 5, 0, 1], "more formats: %s" % str(Camera.choose(offered)))
	check(Camera.choose([FORMATS[2], FORMATS[5]]).is_empty(), "no usable format")

	# The decoder reads nothing with a side under 64 or over 1920.
	var sized: Array = []
	for size: Vector2i in [Vector2i(640, 480), Vector2i(2560, 1440), Vector2i(1536, 2048), Vector2i(64, 48),
			Vector2i(1920, 1920), Vector2i(64, 64)]:
		sized.append({"width": size.x, "height": size.y, "format": "YUV_420_888"})
	check(Camera.choose(sized) == [4, 0, 5], "readable sizes only: %s" % str(Camera.choose(sized)))
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	device.list = [sized[1], sized[2]]
	camera.open()
	check(events == ["failed"] and camera.error == "no usable format", "only unreadable sizes: %s" % camera.error)
	check(device.activations.is_empty(), "never activated")


func check_granted() -> void:
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	check(camera.available, "available")
	camera.open()
	check(camera.state == Camera.State.STARTING and events.is_empty(), "not opened before a frame")
	check(camera.sample().is_empty(), "no sample before a frame")
	show_picture(camera, device)
	check(events == ["opened"], "opened: %s" % str(events))
	check(camera.format == Vector2i(1024, 768) and device.activations == [3], "chose 1024x768")
	var sample := camera.sample()
	var luma: PackedByteArray = sample.get("luma", PackedByteArray())
	check(sample.get("width") == 1024 and sample.get("height") == 768, "sample size")
	check(luma.size() == 1024 * 768 and luma[0] == 77 and luma[luma.size() - 1] == 77, "luma is red")
	device.deliver(3)
	check(events == ["opened"] and camera.frames == 4, "frames counted, opened once")
	camera.open()
	check(device.requests == 1, "a second open does nothing")

	made = setup()
	camera = made[0]
	device = made[1]
	device.present = false
	camera.open()
	check(not camera.available and events == ["failed"] and device.requests == 0, "no camera support")

	made = setup()
	camera = made[0]
	device = made[1]
	device.has_camera = false
	camera.open()
	check(events == ["failed"] and camera.error == "no camera", "no camera")


func check_permission() -> void:
	var made := setup(false)
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	camera.open()
	camera.advance(60.0)
	check(camera.state == Camera.State.ASKING and events.is_empty() and device.activations.is_empty(),
			"waits for the answer however long it takes")
	# Android pauses the app under the permission dialog.
	camera.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	device.permission_result.emit(true)
	camera.advance(1.0)
	check(device.activations.is_empty(), "not activated while paused")
	camera.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	show_picture(camera, device)
	check(events == ["opened"] and device.activations == [3], "opened after the permission")

	made = setup(false)
	camera = made[0]
	device = made[1]
	camera.open()
	device.permission_result.emit(false)
	camera.advance(1.0)
	check(events == ["denied"] and camera.state == Camera.State.CLOSED, "refused")
	check(device.activations.is_empty(), "refused: never activated")
	camera.open()
	check(device.requests == 2, "asks again on the next open")

	made = setup(false)
	camera = made[0]
	device = made[1]
	camera.open()
	camera.close()
	device.permission_result.emit(true)
	camera.advance(1.0)
	check(events.is_empty() and device.activations.is_empty(), "answer after close is ignored")


func check_formats() -> void:
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	device.skewed = [Vector2i(1024, 768)]
	camera.open()
	camera.advance(0.0)
	device.deliver(Camera.BAD_FRAMES - 1)
	check(camera.state == Camera.State.STARTING and device.active, "tolerates late frames")
	device.deliver()
	check(not device.active and camera.error.begins_with("1024x768"), "wrong size gives the format up")
	show_picture(camera, device)
	check(events == ["opened"] and camera.format == Vector2i(1280, 720), "next format")
	check(device.activations == [3, 4], "tried in order: %s" % str(device.activations))

	made = setup()
	camera = made[0]
	device = made[1]
	device.skewed = [Vector2i(1280, 720), Vector2i(1024, 768), Vector2i(640, 480), Vector2i(1920, 1080)]
	camera.open()
	for step in 8:
		camera.advance(0.0)
		device.deliver(Camera.BAD_FRAMES)
	check(events == ["failed"] and camera.state == Camera.State.CLOSED, "every format wrong")
	check(device.activations == [3, 4, 1, 0] and not device.active, "each tried once")

	made = setup()
	camera = made[0]
	device = made[1]
	device.refuses_to_start = true
	camera.open()
	for step in 8:
		camera.advance(0.0)
	check(events == ["failed"] and camera.error.ends_with("did not start"), "never starts")


func check_silent_feed() -> void:
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	camera.open()
	camera.advance(0.0)
	camera.advance(Camera.FORMAT_SECONDS - 0.1)
	check(device.activations == [3] and events.is_empty(), "still waiting")
	camera.advance(0.2)
	camera.advance(0.0)
	check(device.activations == [3, 4], "silent format given up")
	for step in 100:
		camera.advance(0.25)
	check(events == ["failed"], "silent feed fails once: %s" % str(events))
	check(camera.state == Camera.State.CLOSED and not device.active, "silent feed closed")


func check_pause() -> void:
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	camera.open()
	show_picture(camera, device)
	camera.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(not device.active and camera.sample().is_empty(), "released in the background")
	camera.advance(60.0)
	check(device.activations == [3], "stays released")
	camera.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	camera.advance(0.0)
	check(device.active and device.activations == [3, 3], "taken again with the same format")
	check(camera.sample().is_empty(), "no sample until a new frame")
	device.deliver()
	check(events == ["opened", "opened"] and not camera.sample().is_empty(), "picture is back")

	camera.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	camera.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	for step in 100:
		camera.advance(0.25)
	check(events.back() == "failed" and not device.active, "picture does not come back")

	# Paused between choosing a format and activating it.
	made = setup()
	camera = made[0]
	device = made[1]
	camera.open()
	camera.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	camera.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	show_picture(camera, device)
	check(events == ["opened"] and device.activations == [3], "paused before activating")


## Android can take an open camera away while the app stays in front: the frames just stop, and
## the last picture stays.
func check_stopped() -> void:
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	camera.open()
	show_picture(camera, device)
	for step in 10:
		camera.advance(Camera.FORMAT_SECONDS - 0.5)
		device.deliver()
	check(events == ["opened"] and camera.state == Camera.State.OPEN, "a delivering feed stays open")
	device.active = false
	camera.advance(Camera.FORMAT_SECONDS - 0.1)
	check(events == ["opened"] and camera.state == Camera.State.OPEN, "waits for a late frame")
	camera.advance(0.2)
	check(events == ["opened", "failed"] and camera.error == "the picture stopped",
			"a stopped feed fails: %s %s" % [events, camera.error])
	check(camera.state == Camera.State.CLOSED and camera.sample().is_empty(), "stopped feed closed")
	for step in 100:
		camera.advance(0.25)
	check(events == ["opened", "failed"] and device.activations == [3], "once, and nothing else is activated")

	made = setup()
	camera = made[0]
	device = made[1]
	camera.open()
	show_picture(camera, device)
	camera.advance(Camera.FORMAT_SECONDS - 0.5)
	camera.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	camera.advance(60.0)
	camera.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	show_picture(camera, device)
	camera.advance(Camera.FORMAT_SECONDS - 0.5)
	check(events == ["opened", "opened"] and camera.state == Camera.State.OPEN,
			"time paused does not count: %s" % str(events))


func check_close() -> void:
	var made := setup()
	var camera: Camera = made[0]
	var device: FakeDevice = made[1]
	camera.open()
	show_picture(camera, device)
	camera.close()
	camera.close()
	check(not device.active and camera.state == Camera.State.CLOSED, "closed")
	check(camera.sample().is_empty(), "no sample when closed")
	camera.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	camera.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	camera.advance(1.0)
	check(not device.active, "a closed camera stays closed on resume")
	camera.open()
	show_picture(camera, device)
	check(events == ["opened", "opened"], "opens again")
	camera.get_parent().remove_child(camera)
	check(not device.active, "closed when it leaves the tree")
