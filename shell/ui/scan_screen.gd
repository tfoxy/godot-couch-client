extends Control
## Looks for a join link in the camera picture. The first one that names a host closes the
## screen with found(); Cancel, Back and gamepad B close it with cancelled. The camera is
## open only while this screen shows and the app is in front.
##
## Neither a scanned text nor an address is ever logged.

## `others` are the further origins that the link lists for the same game.
const Texts = preload("res://shell/ui/texts.gd")

signal found(origin: String, others: Array[String])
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
## The warnings over the picture: what happened, and what to do.
static var NOT_A_LINK_TITLE := Texts.t("scan.not_game_code")
static var NOT_A_LINK_ADVICE := Texts.t("scan.game_code_advice")
static var NOT_FOUND_TITLE := Texts.t("scan.can_t_find_that_computer")
# The word joiner keeps "Wi-Fi" from being split over two lines.
static var NOT_FOUND_ADVICE := Texts.t("scan.same_wifi_phone")
const WARNING_SECONDS := 3.0
const NOT_FOUND_SECONDS := 5.0
## A code that was warned about is warned about again once it was out of view this long.
const GONE_SECONDS := 2.0
## For a pasted name, on the screen that has the address box.
static var NOT_FOUND := Texts.t("scan.that_name_was_not_found_on_this")
static var LOOKING := Texts.t("scan.looking_for_the_host")
static var DENIED := Texts.t("scan.the_camera_is_not_allowed_allow_it")
static var FAILED := Texts.t("scan.camera_failed")

# Tests replace the camera's device and the resolver before the screen is ready.
var camera := Camera.new()
var resolver := Resolver.new()
var gamepad := ConnectingView.Gamepad.new()
## A shell with an overlay handles Back for the whole stack.
var handles_back := true
## The camera and the decoder are both there.
var available: bool:
	get:
		return camera.available and ClassDB.class_exists(DECODER_CLASS)

var _decoder: RefCounted
var _wait := 0.0
## Time that advance() has seen.
var _clock := 0.0
## How much longer the warning shows.
var _warning_left := 0.0
## The codes warned about, and when each was last read.
var _seen: Dictionary[String, float] = {}
## The code whose name is, or was last, looked up.
var _looking := ""
## The camera was closed because the app left the front, and reopens on return.
var _suspended := false
var _denied := false

@onready var _area: Control = $SafeArea
@onready var _column: VBoxContainer = $SafeArea/Margin/Column
@onready var _picture: Preview = %Picture
@onready var _outline: Control = %Outline
@onready var _warning: PanelContainer = %Warning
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
	_outline.resized.connect(_fit_warning)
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
	_forget()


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
	if not is_processing_input():
		return
	if not visible or _decoder == null:
		return
	_clock += delta
	if _warning.visible:
		_warning_left -= delta
		if _warning_left <= 0:
			_unwarn()
	for text: String in _decoder.call(&"take") as PackedStringArray:
		_read(text)
		if not visible:
			return
	_wait -= delta
	# A refused name is tried again while other codes are still read.
	if _wait > 0 or (resolver.running and not _seen.has(_looking)):
		return
	var sample := camera.sample()
	if sample.is_empty():
		return
	_wait = SAMPLE_SECONDS
	# False while the last frame is still being read; this one is then left out.
	_decoder.call(&"submit", sample.luma, sample.width, sample.height)


func _read(text: String) -> void:
	if _suspended:
		return
	# Warned about, and in view since.
	var held: bool = _seen.has(text) and _clock - _seen[text] < GONE_SECONDS
	if held:
		_seen[text] = _clock
	if resolver.running:
		if text == _looking:
			# Back after being away: a refusal is news again.
			if not held and _seen.erase(text):
				_say(LOOKING)
			return
		# On a first try of a name, the first code that names a host wins.
		if not _seen.has(_looking):
			return
	var target := HostOrigin.scanned_address(text)
	if target.has("origin"):
		_accept(target.origin, HostOrigin.listed_others(target))
	elif target.has("resolve"):
		if not held:
			_seen.erase(text)
			_unwarn()
			_say(LOOKING)
		elif resolver.running:
			return
		_looking = text
		resolver.start(target.resolve, target.port)
	elif not held:
		_seen[text] = _clock
		_warn(NOT_A_LINK_TITLE, NOT_A_LINK_ADVICE, WARNING_SECONDS)


func _on_resolved(origin: String) -> void:
	if not origin.is_empty():
		_accept(origin, HostOrigin.listed_others(HostOrigin.scanned_address(_looking)))
	elif not _seen.has(_looking):
		_seen[_looking] = _clock
		_warn(NOT_FOUND_TITLE, NOT_FOUND_ADVICE, NOT_FOUND_SECONDS)


## Shows the warning over the picture, in place of any line about a lookup.
func _warn(title: String, advice: String, seconds: float) -> void:
	_say("")
	%WarningTitle.text = title
	%WarningAdvice.text = advice
	_warning_left = seconds
	_warning.show()
	_outline.queue_redraw()
	camera.device.vibrate()


func _unwarn() -> void:
	_warning.hide()
	_outline.queue_redraw()


## Drops the warning and what was warned about.
func _forget() -> void:
	_unwarn()
	_seen.clear()
	_looking = ""


func _accept(origin: String, others: Array[String]) -> void:
	camera.device.vibrate()
	close()
	found.emit(origin, others)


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
	_forget()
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
	elif what == NOTIFICATION_WM_GO_BACK_REQUEST and handles_back:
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
	_forget()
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
	_style_warning()


## A raised panel in the warning colours. It is only drawn: the decoder reads the camera's
## frames, not the screen.
func _style_warning() -> void:
	var colour := get_theme_color("all_seats", "Couch")
	var panel := StyleBoxFlat.new()
	panel.bg_color = get_theme_color("all_seats_back", "Couch")
	panel.border_color = colour
	panel.set_border_width_all(_size("focus"))
	panel.set_corner_radius_all(_size("radius_l"))
	panel.set_content_margin_all(_size("space_4"))
	panel.shadow_color = get_theme_color("dim", "Couch")
	panel.shadow_size = _size("space_3")
	panel.shadow_offset = Vector2(0, _size("space_1"))
	_warning.add_theme_stylebox_override("panel", panel)
	$SafeArea/Margin/Column/Outline/Middle/Warning/Rows.add_theme_constant_override(
			"separation", _size("space_2"))
	%WarningIcon.custom_minimum_size = Vector2.ONE * _size("touch")
	%WarningIcon.modulate = colour
	for label: Label in [%WarningTitle, %WarningAdvice]:
		label.add_theme_color_override("font_color", colour)
	%WarningAdvice.add_theme_font_size_override("font_size", _size("text_l"))


## The labels wrap, so they need their width: a dialog's, or what the screen has.
func _fit_warning() -> void:
	var inside := minf(_size("dialog"), _outline.size.x - 2 * _size("space_4"))
	for label: Label in [%WarningTitle, %WarningAdvice]:
		label.custom_minimum_size.x = inside


## A square in the middle of the free space, as a guide; codes count anywhere.
func _draw_outline() -> void:
	var side := minf(_outline.size.x, _outline.size.y)
	var square := Rect2((_outline.size - Vector2(side, side)) / 2, Vector2(side, side))
	_outline.draw_rect(square.grow(-_size("focus")), _outline_colour(), false, _size("focus"))


func _outline_colour() -> Color:
	return get_theme_color("all_seats" if _warning.visible else "accent", "Couch")


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


func _enter_tree() -> void:
	Texts.localize_scene(self)
