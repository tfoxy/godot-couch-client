extends Node
## The layered launch scene has no pack or publisher lifecycle.

signal session_ready(host: SessionHost, offer: Dictionary)
signal settings_requested
signal fullscreen_requested
signal back_requested

const SessionHost = preload("res://shell/session/host.gd")
const HostsScreen = preload("res://shell/ui/hosts_screen.gd")
const ConnectingView = preload("res://shell/ui/connecting_view.gd")
const SavedHosts = preload("res://shell/net/saved_hosts.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")

const Attempt = preload("res://shell/session/attempt.gd")
const SessionPanel = preload("res://shell/session/panel.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")

var _attempt: Attempt
var _host_name: String
var _anchor: String
var _previous_mode := -1
var _keep_on := false
var _suspended := false
var _focused := true
var _epoch := 0
var _edge_finger := -1
var _edge_start := Vector2.ZERO
var _retrying := false
var _host: SessionHost
var _playing: bool = false
var _consumed: Dictionary = {}
@onready var _panel: SessionPanel = $Panel
@onready var _button: Button = $Settings
@onready var _hosts: HostsScreen = $HostsScreen
@onready var _connecting: ConnectingView = $ConnectingView


func _ready() -> void:
	_hosts.layered = true
	_hosts.settings = PlayerSettings.new()
	_hosts.saved_hosts = SavedHosts.new(true)
	_hosts.host_selected.connect(_connect_host)
	_connecting.cancelled.connect(_leave)
	session_ready.connect(_start)
	settings_requested.connect(_toggle_panel)
	back_requested.connect(_toggle_panel)
	fullscreen_requested.connect(_toggle_fullscreen)
	_button.pressed.connect(_toggle_panel)
	_panel.resume.connect(_toggle_panel)
	_panel.leave.connect(_leave)
	_panel.change_rate.connect(_change_rate)
	_panel.resized.connect(_place_button)
	_hosts.present("")


func return_to_hosts(reason: String) -> void:
	_drop_attempt()
	_suspended = false
	_retrying = false
	if _previous_mode >= 0:
		get_window().mode = _previous_mode
		_previous_mode = -1
	if _host != null:
		_host.queue_free()
		_host = null
	_connecting.hide()
	_hosts.present(reason)


func _connect_host(origin: String, host_name: String) -> void:
	if _host != null:
		return
	_keep_on = DisplayServer.screen_is_kept_on()
	_host_name = host_name
	_hosts.dismiss()
	_connecting.present(host_name)
	var host := SessionHost.new(origin)
	_host = host
	add_child(host)
	_fetch(host)


func _fetch(host: SessionHost) -> void:
	var epoch := _epoch
	var offer: Dictionary = await host.start(["stream"], "C", func() -> bool: return epoch == _epoch)
	if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
		return
	if not offer.get("ok", false):
		match offer.get("error"):
			"legacy": return_to_hosts("Use the previous client or update the host.")
			"seat_unavailable": return_to_hosts("The host needs a seat choice before joining.")
			_: return_to_hosts("Cannot start a session. Check the address or update the host.")
		return
	_hosts.saved_hosts.remember(host.origin, _host_name)
	session_ready.emit(host, offer)


func _start(host: SessionHost, offer: Dictionary) -> void:
	_anchor = offer.settingsAnchor
	_attempt = Attempt.new()
	add_child(_attempt)
	move_child(_attempt, 0)
	_attempt.closed.connect(_closed)
	_attempt.progress.connect(_connecting.report)
	_attempt.submitted.connect(_submitted)
	_attempt.access_changed.connect(_panel.refresh)
	_attempt.settings_changed.connect(_panel.refresh)
	_attempt.start(host, offer, _hosts.settings.player_name)


func _submitted() -> void:
	_playing = true
	_retrying = false
	_connecting.hide()
	if not OS.has_feature("mobile") and _previous_mode < 0:
		_previous_mode = get_window().mode
		get_window().mode = Window.MODE_FULLSCREEN
	DisplayServer.screen_set_keep_on(_hosts.settings.keep_screen_on)
	_place_button()


func _place_button() -> void:
	if not _playing or not _hosts.get_node("%ShowSettings").button_pressed or _panel.visible:
		_button.hide()
		return
	var area := Layout.safe_rect(_panel)
	var factor := minf(area.size.x / 440, area.size.y / 400)
	_button.size = Vector2(100, 44)
	_button.scale = Vector2.ONE * factor
	var room := area.size - _button.size * factor
	var x := 0.0 if _anchor.ends_with("left") else (0.5 if _anchor.ends_with("center") else 1.0)
	_button.position = area.position + room * Vector2(x, 0 if _anchor.begins_with("top") else 1)
	_button.show()


func _change_rate(rate: int) -> void:
	_attempt.event({"type": "settings", "values": {"refreshRate": rate}})


func _toggle_panel() -> void:
	if _panel.confirmation.dismiss():
		return
	if _panel.visible:
		_panel.close()
	elif _attempt != null:
		_attempt.cancel_input()
		if _playing:
			_panel.open(_attempt)
	_place_button()


func _toggle_fullscreen() -> void:
	if _attempt == null:
		return
	_attempt.cancel_input()
	if not _playing:
		return
	var window := get_window()
	window.mode = Window.MODE_WINDOWED if window.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN


func _leave() -> void:
	if _attempt != null:
		_attempt.event({"type": "leave"})
	else:
		return_to_hosts("")


func _drop_attempt() -> void:
	_edge_finger = -1
	_consumed.clear()
	_panel.close()
	_button.hide()
	_playing = false
	if _attempt != null:
		_attempt.queue_free()
		_attempt = null
	DisplayServer.screen_set_keep_on(_keep_on)


func _closed(reason: String, message: String) -> void:
	var reconnect := _previous_mode >= 0 or _playing or _suspended
	if _suspended:
		_drop_attempt()
		return
	if not message.is_empty():
		return_to_hosts(message)
	elif reason == "disconnected" and reconnect and not _retrying:
		_drop_attempt()
		_retrying = true
		_connecting.present(_host_name)
		_retry(_host)
	elif reason == "left":
		return_to_hosts("You left the session.")
	elif reason in ["disconnected", "invalid_control", "overflow"]:
		return_to_hosts("The session ended. Try connecting again.")
	else:
		return_to_hosts(reason)


func _retry(host: SessionHost) -> void:
	var epoch := _epoch
	await get_tree().create_timer(0.5).timeout
	if epoch == _epoch and is_instance_valid(host) and host == _host and not _suspended:
		_fetch(host)


func _input(event: InputEvent) -> void:
	if not _playing or not _focused or _suspended:
		return
	if _hosts.edge_settings and _edge_gesture(event):
		get_viewport().set_input_as_handled()
		return
	if OS.has_feature("mobile") or not event is InputEventKey:
		return
	var key: Key = event.keycode if event.keycode else event.physical_keycode
	if key == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		if event.pressed and not event.echo:
			if _panel.visible or _panel.confirmation.visible:
				_toggle_panel()
			else:
				_attempt.cancel_input()
				_panel.ask_leave()
	elif _consumed.has(key):
		if not event.pressed:
			_consumed.erase(key)
		get_viewport().set_input_as_handled()
	elif event.pressed and not event.echo and event.ctrl_pressed and event.shift_pressed and event.alt_pressed \
			and not event.meta_pressed and key in [KEY_S, KEY_F]:
		get_viewport().set_input_as_handled()
		_consumed[key] = true
		if key == KEY_S:
			settings_requested.emit()
		else:
			fullscreen_requested.emit()


# Reserve a narrow strip at the safe edge on phones without a system Back event.
func _edge_gesture(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		if not event.pressed and event.index == _edge_finger:
			_edge_finger = -1
			return true
		if event.pressed and _edge_finger < 0 and not _panel.visible and not _panel.confirmation.visible:
			var area := Layout.safe_rect(_panel)
			if absf(event.position.x - area.position.x) <= area.size.x * 0.025:
				_edge_finger = event.index
				_edge_start = event.position
				return true
	if event is InputEventScreenDrag and event.index == _edge_finger:
		if not _panel.visible and event.position.x - _edge_start.x > Layout.safe_rect(_panel).size.x * 0.12:
			_toggle_panel()
		return true
	return false


func _unhandled_input(event: InputEvent) -> void:
	if _playing and _focused and not _suspended and not _panel.visible and not _panel.confirmation.visible:
		_attempt.forward(event)


func _notification(what: int) -> void:
	if not is_node_ready():
		return
	match what:
		NOTIFICATION_APPLICATION_FOCUS_IN, NOTIFICATION_WM_WINDOW_FOCUS_IN:
			_focused = true
		NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT:
			_focused = false
			_edge_finger = -1
			_consumed.clear()
			if _attempt != null:
				_attempt.cancel_input()
		NOTIFICATION_WM_GO_BACK_REQUEST:
			if _playing:
				back_requested.emit()
			elif _host != null:
				_leave()
		NOTIFICATION_APPLICATION_PAUSED:
			if _host == null or _suspended:
				return
			_epoch += 1
			_suspended = true
			if _attempt != null:
				_attempt.event({"type": "disconnect"})
				_connecting.present(_host_name)
		NOTIFICATION_APPLICATION_RESUMED:
			if _suspended:
				_suspended = false
				_fetch(_host)
		NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE:
			_place_button()
