extends Control
## Looks for a join link in the camera picture. The first one that names a host closes the
## screen with found(); Cancel, Back and gamepad B close it with cancelled. The camera is
## open only while this screen shows and the app is in front.
##
## Neither a scanned text nor an address is ever logged.

signal found(origin: String)
signal cancelled

const Camera = preload("res://shell/scan/camera.gd")
const Resolver = preload("res://shell/scan/resolver.gd")
const Preview = preload("res://shell/scan/preview.gd")
const HostOrigin = preload("res://shell/net/host_origin.gd")
const ScreenLayout = preload("screen_layout.gd")
const Prompt = preload("confirm_dialog.gd")
const ConnectingView = preload("connecting_view.gd")

const DECODER_CLASS: StringName = &"CouchQr"
## Between two samples; a little under a fifth of a second, so that five a second are read.
const SAMPLE_SECONDS := 0.18
const NOT_A_LINK := "This code is not a game link"
const NOT_FOUND := "That name was not found on this network"
const LOOKING := "Looking for the host…"
const DENIED := "The camera is not allowed. Allow it in the phone's settings, or enter the address instead."
const FAILED := "The camera did not start. Enter the address instead."

# Tests replace the camera's device and the resolver before the screen is ready.
var camera := Camera.new()
var resolver := Resolver.new()
var gamepad := ConnectingView.Gamepad.new()
## The camera and the decoder are both there.
var available: bool:
	get:
		return camera.available and ClassDB.class_exists(DECODER_CLASS)

var _decoder: RefCounted
var _wait := 0.0
## The camera was closed because the app left the front, and reopens on return.
var _suspended := false
var _denied := false

@onready var _area: Control = $SafeArea
@onready var _column: VBoxContainer = $SafeArea/Margin/Column
@onready var _picture: Preview = %Picture
@onready var _outline: Control = %Outline
@onready var _settings: Button = %OpenSettings


func _ready() -> void:
	_style()
	add_child(camera)
	add_child(resolver)
	camera.opened.connect(_on_opened)
	camera.denied.connect(_on_denied)
	camera.failed.connect(_on_failed)
	resolver.finished.connect(_on_resolved)
	%Cancel.pressed.connect(cancel)
	_settings.pressed.connect(func() -> void: camera.device.open_settings())
	_outline.draw.connect(_draw_outline)
	resized.connect(_fit)
	_fit()


func open() -> void:
	if visible or not available:
		return
	_new_decoder()
	_wait = 0.0
	_suspended = false
	_denied = false
	_settings.hide()
	_guide(true)
	_say("")
	show()
	_fit()
	%Cancel.grab_focus()
	camera.open()


## Releases the camera. Nothing is emitted.
func close() -> void:
	hide()
	_picture.hide()
	camera.close()
	resolver.cancel()
	_decoder = null
	_suspended = false


func cancel() -> void:
	if not visible:
		return
	close()
	cancelled.emit()


func _process(delta: float) -> void:
	if not visible:
		return
	if _picture.visible:
		_picture.fit(size, camera.picture_transform())
	advance(delta)


## Reads what the decoder found and gives it the next sample, called every frame.
func advance(delta: float) -> void:
	if not visible or _decoder == null:
		return
	for text: String in _decoder.call(&"take") as PackedStringArray:
		_read(text)
		if not visible:
			return
	_wait -= delta
	if _wait > 0 or resolver.running:
		return
	var sample := camera.sample()
	if sample.is_empty():
		return
	_wait = SAMPLE_SECONDS
	# False while the last frame is still being read; this one is then left out.
	_decoder.call(&"submit", sample.luma, sample.width, sample.height)


func _read(text: String) -> void:
	# A name is being looked up: the first code that names a host wins.
	if resolver.running or _suspended:
		return
	var target := HostOrigin.scanned_address(text)
	if target.has("origin"):
		_accept(target.origin)
	elif target.has("resolve"):
		# Over a refusal the same code would only flicker.
		if %Notice.text != NOT_FOUND:
			_say(LOOKING)
		resolver.start(target.resolve, target.port)
	else:
		_say(NOT_A_LINK)


func _on_resolved(origin: String) -> void:
	if origin.is_empty():
		_say(NOT_FOUND)
	else:
		_accept(origin)


func _accept(origin: String) -> void:
	camera.device.vibrate()
	close()
	found.emit(origin)


func _on_opened() -> void:
	_picture.show_camera(camera)
	_picture.fit(size, camera.picture_transform())


func _on_denied() -> void:
	_denied = true
	_guide(false)
	_say(DENIED)
	_settings.visible = camera.device.can_open_settings()
	if _settings.visible:
		_settings.grab_focus()


func _on_failed() -> void:
	print("[scan] camera failed: " + camera.error)
	_picture.hide()
	_guide(false)
	_say(FAILED)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		# A screen freed before it entered the tree never took these as children.
		for node: Node in [camera, resolver]:
			if node.get_parent() == null:
				node.free()
	elif what in Prompt.AWAY:
		gamepad.presses.clear()
		_suspend()
	elif what in [NOTIFICATION_APPLICATION_FOCUS_IN, NOTIFICATION_WM_WINDOW_FOCUS_IN,
			NOTIFICATION_APPLICATION_RESUMED]:
		_resume()
	elif what == NOTIFICATION_WM_GO_BACK_REQUEST:
		cancel()
	elif is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func _suspend() -> void:
	# The permission dialog takes the focus too, and closing would drop its answer.
	if not visible or camera.state not in [Camera.State.STARTING, Camera.State.OPEN]:
		return
	_suspended = true
	# It holds what it read until that is taken, which must not happen after the return.
	_new_decoder()
	_picture.hide()
	camera.close()
	resolver.cancel()
	if %Notice.text == LOOKING:
		_say("")


## With no result of an earlier frame.
func _new_decoder() -> void:
	_decoder = ClassDB.instantiate(DECODER_CLASS) as RefCounted


func _resume() -> void:
	if not visible:
		return
	if _suspended:
		_suspended = false
		camera.open()
	elif _denied and camera.device.permission_granted():
		# Allowed in the settings meanwhile. Asking again here would prompt unbidden.
		_denied = false
		_settings.hide()
		_guide(true)
		_say("")
		%Cancel.grab_focus()
		camera.open()


func _input(event: InputEvent) -> void:
	if gamepad.take(self, event, cancel, %Cancel.grab_focus):
		return
	if visible and Prompt.is_back(event):
		get_viewport().set_input_as_handled()
		cancel()


## The line and the outline that say where to point, only while a picture can come. Without
## them the message and the buttons stand in the middle.
func _guide(on: bool) -> void:
	%HintPanel.visible = on
	_outline.visible = on
	_column.alignment = BoxContainer.ALIGNMENT_BEGIN if on else BoxContainer.ALIGNMENT_CENTER


func _say(text: String) -> void:
	%Notice.text = text
	%NoticePanel.visible = not text.is_empty()


func _fit() -> void:
	ScreenLayout.fit_phone(self, _area)


## The theme gives colours and text sizes; the lengths it has no style for are set here.
func _style() -> void:
	$Background.color = get_theme_color("ground", "Couch")
	for margin: String in ["margin_left", "margin_top", "margin_right", "margin_bottom"]:
		$SafeArea/Margin.add_theme_constant_override(margin, _size("space_3"))
	_column.add_theme_constant_override("separation", _size("space_3"))
	$SafeArea/Margin/Column/Buttons.add_theme_constant_override("separation", _size("space_3"))
	var touch := _size("touch")
	for button: Button in [_settings, %Cancel]:
		button.custom_minimum_size = Vector2(touch + touch, touch)


## A square in the middle of the free space, as a guide; codes count anywhere.
func _draw_outline() -> void:
	var side := minf(_outline.size.x, _outline.size.y)
	var square := Rect2((_outline.size - Vector2(side, side)) / 2, Vector2(side, side))
	_outline.draw_rect(square.grow(-_size("focus")), get_theme_color("accent", "Couch"), false,
		_size("focus"))


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")
