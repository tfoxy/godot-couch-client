extends Control

signal leave
signal resume
signal change_rate(rate: int)

const Layout = preload("res://shell/ui/screen_layout.gd")
const Attempt = preload("attempt.gd")
const Dialog = preload("res://shell/ui/confirm_dialog.tscn")

var confirmation := Dialog.instantiate()
var _attempt: Attempt
var _pending_rate := 0
var _frames := 0
var _elapsed := 0.0


func _ready() -> void:
	add_child(confirmation)
	confirmation.confirmed.connect(_confirm)
	%Resume.pressed.connect(func() -> void: resume.emit())
	%Leave.pressed.connect(ask_leave)
	%Rate30.pressed.connect(_ask_rate.bind(30))
	%Rate60.pressed.connect(_ask_rate.bind(60))
	resized.connect(_fit)
	set_process(false)


func _fit() -> void:
	Layout.fit_phone(self, $SafeArea, Vector2(440, 400))
	var available: Vector2 = $SafeArea.size
	var width := minf(available.x - 24, 360)
	var height := minf(available.y - 24, 330)
	%Card.size = Vector2(width, height)
	%Card.position = available - %Card.size - Vector2(12, 12)
	if available.y > available.x:
		%Card.position.x = (available.x - width) / 2


func open(attempt: Attempt) -> void:
	_attempt = attempt
	show()
	_fit()
	refresh()
	%Resume.grab_focus()
	%Fps.text = "Measuring…"
	_frames = 0
	_elapsed = 0
	attempt.view._start_frame_metrics(_frame)
	set_process(true)


func close() -> void:
	confirmation.hide()
	if _attempt != null:
		_attempt.view._stop_frame_metrics()
		_attempt = null
	set_process(false)
	hide()


func _frame() -> void:
	_frames += 1


func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed >= 1:
		%Fps.text = "%d FPS" % roundi(_frames / _elapsed)
		_elapsed = 0
		_frames = 0


func refresh() -> void:
	if _attempt == null:
		return
	%Access.text = "Playing" if _attempt.allowed else "View only"
	var rate: int = _attempt.values.get("refreshRate", 0)
	%Rate30.disabled = not _attempt.allowed or rate == 30
	%Rate60.disabled = not _attempt.allowed or rate == 60
	if not _attempt.allowed and _pending_rate:
		confirmation.dismiss()


func ask_leave() -> void:
	_pending_rate = 0
	confirmation.message = "Leave this session?"
	confirmation.ok_text = "Leave"
	confirmation.popup_centered()


func _ask_rate(rate: int) -> void:
	_pending_rate = rate
	confirmation.message = "Change the host frame limit to %d FPS for everyone?" % rate
	confirmation.ok_text = "Change"
	confirmation.popup_centered()


func _confirm() -> void:
	if _pending_rate == 0:
		leave.emit()
	elif _attempt != null and _attempt.allowed:
		change_rate.emit(_pending_rate)
