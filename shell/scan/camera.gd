extends Node
## A live picture from the back camera and luma samples of it.
##
## open() asks for the permission when needed. It ends in opened, denied or failed. While open,
## the camera is released when the app goes to the background and taken again when it returns;
## opened is then emitted again, or failed if the picture does not come back. failed also follows
## opened when the frames stop.

signal opened
signal denied
signal failed

const Device = preload("res://shell/scan/device.gd")

const FORMAT := "YUV_420_888"
## The narrowest and widest picture wanted. A wider one is scaled down by the decoder.
const MIN_WIDTH := 1024
const MAX_WIDTH := 1280
## The engine copies planes without their row stride, so rows must need no padding.
const ROW_ALIGNMENT := 64
## The sides of a frame that the decoder reads.
const MIN_SIDE := 64
const MAX_SIDE := 1920
## How long one format may take to show a picture of its own size, and how long an open camera
## may go without a frame.
const FORMAT_SECONDS := 2.0
## How long all formats together may take.
const OPEN_SECONDS := 8.0
## Frames of a wrong size before a format is given up. A frame of the last format may arrive late.
const BAD_FRAMES := 5

enum State { CLOSED, ASKING, STARTING, OPEN }

## Replaced by tests before open().
var device: Device = Device.new()
var state := State.CLOSED
## The size of the chosen format.
var format := Vector2i.ZERO
## Frames delivered since open().
var frames := 0
## Why the last open() failed, or why the last format was given up.
var error := ""
var available: bool:
	get:
		return device.supported()

var _candidates: Array[int] = []
var _index := -1
## The chosen format is activated on the next advance().
var _pending := false
var _active := false
var _paused := false
var _elapsed := 0.0
var _waited := 0.0
var _bad := 0


## Usable entries of a feed's formats, in the order to try them: the smallest within the wanted
## widths first, then wider ones from the smallest, then narrower ones from the largest.
static func choose(formats: Array) -> Array[int]:
	var fit: Array[int] = []
	for index in formats.size():
		var entry: Dictionary = formats[index]
		var width: int = entry.get("width", 0)
		var height: int = entry.get("height", 0)
		if entry.get("format", "") == FORMAT and width % ROW_ALIGNMENT == 0 \
				and mini(width, height) >= MIN_SIDE and maxi(width, height) <= MAX_SIDE:
			fit.append(index)
	fit.sort_custom(func(a: int, b: int) -> bool:
		return _rank(formats[a]) < _rank(formats[b]))
	return fit


static func _rank(entry: Dictionary) -> Array:
	var width: int = entry.get("width", 0)
	var pixels: int = width * int(entry.get("height", 0))
	if width < MIN_WIDTH:
		return [2, -pixels]
	return [1 if width > MAX_WIDTH else 0, pixels]


func open() -> void:
	if state != State.CLOSED:
		return
	error = ""
	frames = 0
	if not available:
		_fail("no camera support")
		return
	if not device.permission_result.is_connected(_on_permission):
		device.permission_result.connect(_on_permission)
		device.frame_arrived.connect(_on_frame)
	state = State.ASKING
	if device.request_permission():
		_start()


func close() -> void:
	_release()
	state = State.CLOSED
	_candidates.clear()
	_pending = false


## {luma: PackedByteArray, width: int, height: int}, or empty while there is no picture.
func sample() -> Dictionary:
	if state != State.OPEN or _paused:
		return {}
	var image := device.luma_image()
	if image == null or image.get_size() != format:
		return {}
	image.convert(Image.FORMAT_R8)
	return {"luma": image.get_data(), "width": image.get_width(), "height": image.get_height()}


## For the preview, once opened. Planes are as the sensor sees them; see picture_transform().
func luma_texture() -> Texture2D:
	return device.texture(CameraServer.FEED_Y_IMAGE)


func chroma_texture() -> Texture2D:
	return device.texture(CameraServer.FEED_CBCR_IMAGE)


## Changes when the phone turns.
func picture_transform() -> Transform2D:
	return device.transform()


## One step of the opening, and then of the watch for frames, called every frame.
func advance(delta: float) -> void:
	if _paused:
		return
	if state == State.OPEN:
		# Android takes a camera away without a word: the last picture just stays.
		_waited += delta
		if _waited >= FORMAT_SECONDS:
			_fail("the picture stopped")
		return
	if state != State.STARTING:
		return
	_elapsed += delta
	if _elapsed >= OPEN_SECONDS:
		_fail("no picture" if error.is_empty() else error)
	elif _pending:
		_activate()
	else:
		_waited += delta
		if _waited >= FORMAT_SECONDS:
			_reject("no picture")


func _process(delta: float) -> void:
	advance(delta)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		_paused = true
		_release()
	elif what == NOTIFICATION_APPLICATION_RESUMED and _paused:
		_paused = false
		if state == State.STARTING or state == State.OPEN:
			if not _pending:
				_candidates.push_front(_index)
				_next()
			state = State.STARTING
			_elapsed = 0.0
	elif what == NOTIFICATION_EXIT_TREE:
		close()


func _on_permission(granted: bool) -> void:
	if state != State.ASKING:
		return
	if granted:
		_start()
	else:
		state = State.CLOSED
		denied.emit()


func _start() -> void:
	if not device.acquire():
		_fail("no camera")
		return
	_candidates = choose(device.formats())
	if _candidates.is_empty():
		_fail("no usable format")
		return
	state = State.STARTING
	_elapsed = 0.0
	_next()


func _next() -> void:
	_index = _candidates.pop_front()
	_pending = true


func _activate() -> void:
	_pending = false
	_waited = 0.0
	_bad = 0
	var entry: Dictionary = device.formats()[_index]
	format = Vector2i(entry.get("width", 0), entry.get("height", 0))
	_active = device.set_format(_index) and device.set_active(true)
	if not _active:
		_reject("did not start")


func _on_frame() -> void:
	if not _active:
		return
	frames += 1
	if state == State.OPEN:
		_waited = 0.0
	if state != State.STARTING:
		return
	var image := device.luma_image()
	if image != null and image.get_size() == format:
		state = State.OPEN
		_waited = 0.0
		error = ""
		opened.emit()
		return
	_bad += 1
	if _bad >= BAD_FRAMES:
		_reject("picture is %s" % ("missing" if image == null else str(image.get_size())))


func _reject(reason: String) -> void:
	_release()
	error = "%dx%d: %s" % [format.x, format.y, reason]
	if _candidates.is_empty():
		_fail(error)
	else:
		_next()


func _release() -> void:
	if _active:
		_active = false
		device.set_active(false)


func _fail(reason: String) -> void:
	close()
	error = reason
	failed.emit()
