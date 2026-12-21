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
var _pending_edit := {}
var _frames := 0
var _elapsed := 0.0


func _ready() -> void:
	add_child(confirmation)
	confirmation.confirmed.connect(_confirm)
	confirmation.cancelled.connect(_reset_confirmation)
	%ProfileFields.edit.connect(_edit)
	%ProfileFields.choose.connect(_choose)
	%Resume.pressed.connect(func() -> void: resume.emit())
	%Leave.pressed.connect(ask_leave)
	%Rate30.pressed.connect(_ask_rate.bind(30))
	%Rate60.pressed.connect(_ask_rate.bind(60))
	resized.connect(_fit)
	set_process(false)


func _fit() -> void:
	Layout.fit_phone(self, $SafeArea, Vector2(440, 400))
	var available: Vector2 = $SafeArea.size
	var extended: bool = %ProfileScroll.visible
	var width := minf(available.x - 24, 408 if extended else 360)
	var height := minf(available.y - 24, 570 if extended else 330)
	%Card.size = Vector2(width, height)
	%Card.position = available - %Card.size - Vector2(12, 12)
	if available.y > available.x:
		%Card.position.x = (available.x - width) / 2


func open(attempt: Attempt) -> void:
	_attempt = attempt
	var extended := attempt.profile != null
	%ProfileScroll.visible = extended
	var body := $SafeArea/Card/Body
	body.get_node("Limit").visible = not extended
	body.get_node("Rates").visible = not extended
	body.get_node("Spacer").visible = not extended
	body.get_node("Footer").vertical = not extended
	if extended:
		%ProfileFields.build(attempt.profile)
		%ProfileScroll.scroll_vertical = 0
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
	_reset_confirmation()
	%ProfileFields.clear()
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
	if _attempt.profile != null:
		%ProfileFields.refresh(_attempt.profile, _attempt.allowed and _attempt._seat_request < 0)
	if not _attempt.allowed and (_pending_rate or not _pending_edit.is_empty()):
		confirmation.dismiss()


func ask_leave() -> void:
	_reset_confirmation()
	confirmation.message = "Leave this session?"
	confirmation.ok_text = "Leave"
	confirmation.popup_centered()


func _ask_rate(rate: int) -> void:
	_reset_confirmation()
	_pending_rate = rate
	confirmation.message = "Change the host frame limit to %d FPS for everyone?" % rate
	confirmation.ok_text = "Change"
	confirmation.popup_centered()


func _reset_confirmation() -> void:
	_pending_edit = {}
	_pending_rate = 0
	confirmation.subject = ""


func _choose(kind: String, id: String, revision: int) -> void:
	if _attempt == null or confirmation.visible:
		return
	if _attempt.select(kind, id, revision):
		if kind == "action":
			resume.emit()
		else:
			refresh()


func _edit(method: String, args: Dictionary, title: String, confirmed := false) -> void:
	if _attempt == null or not _attempt.allowed or _attempt.profile == null or confirmation.visible:
		return
	var profile := _attempt.profile
	var reply := profile.change(method, args, confirmed)
	%ProfileFields.refresh(profile, _attempt.allowed, true)
	if reply.get("needs_host_confirm", false):
		_pending_edit = {"method": method, "args": args}
		confirmation.message = "Change settings for everyone?"
		confirmation.subject = title
		confirmation.ok_text = "Change"
		confirmation.popup_centered()
	elif reply.get("ok", false):
		var host_patch := {}
		for item: Dictionary in profile.definitions.settings:
			if item.get("scope") == "host" and reply.live.has(item.key):
				host_patch[item.key] = reply.live[item.key]
		if not host_patch.is_empty():
			_attempt.event({"type": "settings", "values": host_patch})


func _confirm() -> void:
	var edit := _pending_edit
	var rate := _pending_rate
	_reset_confirmation()
	if not edit.is_empty():
		_edit(edit.method, edit.args, "", true)
	elif rate == 0:
		leave.emit()
	elif _attempt != null and _attempt.allowed:
		change_rate.emit(rate)
