extends Control
## Measures the camera wrapper on a device and prints one JSON line per result.

const Texts = preload("res://shell/ui/texts.gd")

signal finished

const Camera = preload("res://shell/scan/camera.gd")
const Preview = preload("res://shell/scan/preview.gd")

const PNG := "user://camera_check_luma.png"

var camera := Camera.new()
var sample_count := 100
var sample_seconds := 0.2
var cycle_count := 30
## The printed results, in order.
var results: Array[Dictionary] = []

var _turn := Transform2D()

@onready var _preview: Preview = $Preview
@onready var _status: Label = $Status


func _ready() -> void:
	DisplayServer.screen_set_keep_on(true)
	_preview.hide()
	add_child(camera)
	_run.call_deferred()


func _notification(what: int) -> void:
	# A check freed before it entered the tree never took the camera as a child.
	if what == NOTIFICATION_PREDELETE and camera.get_parent() == null:
		camera.free()


func _process(_delta: float) -> void:
	if not _preview.visible:
		return
	var turn := camera.picture_transform()
	_preview.fit(size, turn)
	if turn != _turn:
		_report_transform(turn)


func _run() -> void:
	if await _open():
		_report_format()
		_show_preview()
		await _measure()
		camera.close()
		_preview.hide()
		await _cycle()
	_report("done", {})
	_status.text = Texts.t("scan.camera_check_done")
	finished.emit()


## Opens the camera, and says so when it does not open.
func _open() -> bool:
	camera.open()
	while camera.state != Camera.State.OPEN and camera.state != Camera.State.CLOSED:
		await get_tree().process_frame
	if camera.state == Camera.State.OPEN:
		return true
	_report("error", {"error": camera.error if camera.error != "" else "permission refused"})
	return false


## One short line each: the log cuts a long one.
func _report_format() -> void:
	for entry: Dictionary in camera.device.formats():
		_report("offered", {"width": entry.get("width"), "height": entry.get("height"),
			"format": entry.get("format")})
	_report("format", {
		"width": camera.format.x,
		"height": camera.format.y,
		"format": Camera.FORMAT,
		"rejected": camera.error,
	})


func _report_transform(turn: Transform2D) -> void:
	_turn = turn
	_report("transform", {"transform": [turn.x.x, turn.x.y, turn.y.x, turn.y.y]})


func _show_preview() -> void:
	_preview.show_camera(camera)
	var turn := camera.picture_transform()
	_preview.fit(size, turn)
	_report_transform(turn)


func _measure() -> void:
	_status.text = Texts.t("scan.sampling_the_camera")
	var times: Array[float] = []
	var last := {}
	var empty := 0
	var frames := camera.frames
	var drawn := Engine.get_process_frames()
	var started := Time.get_ticks_usec()
	for index in sample_count:
		await get_tree().create_timer(sample_seconds).timeout
		var before := Time.get_ticks_usec()
		var sample := camera.sample()
		var spent := (Time.get_ticks_usec() - before) / 1000.0
		if sample.is_empty():
			empty += 1
		else:
			times.append(spent)
			last = sample
	var seconds := (Time.get_ticks_usec() - started) / 1000000.0
	times.sort()
	_report("sampling", {
		"samples": times.size(),
		"empty": empty,
		"median_ms": percentile(times, 0.5),
		"p95_ms": percentile(times, 0.95),
		"max_ms": percentile(times, 1.0),
		"preview_fps": (camera.frames - frames) / seconds,
		"app_fps": (Engine.get_process_frames() - drawn) / seconds,
		"seconds": seconds,
	})
	if not last.is_empty():
		_save(last)


## Nearest rank, of sorted values; -1 when there are none.
static func percentile(sorted: Array[float], share: float) -> float:
	if sorted.is_empty():
		return -1.0
	return sorted[clampi(ceili(share * sorted.size()) - 1, 0, sorted.size() - 1)]


func _save(sample: Dictionary) -> void:
	var image := Image.create_from_data(
			sample.width, sample.height, false, Image.FORMAT_L8, sample.luma)
	var error := image.save_png(PNG)
	_report("png", {"path": ProjectSettings.globalize_path(PNG), "saved": error == OK})


## Each cycle counts as live only when new frames follow the opening.
func _cycle() -> void:
	_status.text = Texts.t("scan.opening_and_closing_the_camera")
	var times: Array[float] = []
	var live := 0
	for index in cycle_count:
		var started := Time.get_ticks_usec()
		if not await _open():
			break
		times.append((Time.get_ticks_usec() - started) / 1000.0)
		var frames := camera.frames
		var deadline := Time.get_ticks_msec() + 2000
		while camera.frames < frames + 3 and Time.get_ticks_msec() < deadline:
			await get_tree().process_frame
		if camera.frames >= frames + 3 and not camera.sample().is_empty():
			live += 1
		camera.close()
		await get_tree().create_timer(sample_seconds).timeout
	times.sort()
	_report("cycles", {
		"cycles": cycle_count,
		"opened": times.size(),
		"live": live,
		"median_open_ms": percentile(times, 0.5),
		"max_open_ms": percentile(times, 1.0),
	})


func _report(result: String, values: Dictionary) -> void:
	var line := {"check": "camera", "result": result}
	line.merge(values)
	results.append(line)
	print(JSON.stringify(line))


func _enter_tree() -> void:
	Texts.localize_scene(self)
