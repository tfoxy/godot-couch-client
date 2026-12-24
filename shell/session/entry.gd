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

const Profile = preload("res://shell/session/profile.gd")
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
var _preference := ""
var _local_join_confirmed := false
var _selected_seat := ""
var _offer := {}
var _offered_generation := 0
var _profile: Profile
var _playing: bool = false
var _consumed: Dictionary = {}
@onready var _panel: SessionPanel = $Panel
@onready var _button: Button = $Settings
@onready var _hosts: HostsScreen = $HostsScreen
@onready var _connecting: ConnectingView = $ConnectingView


func _ready() -> void:
	%Layers.resized.connect(_fit_layers)
	%JoinPrediction.pressed.connect(_choose.bind("A"))
	%JoinProfile.pressed.connect(_choose.bind("B"))
	%JoinStream.pressed.connect(_choose.bind("C"))
	%CancelJoin.pressed.connect(_leave)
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
	_epoch += 1
	_preference = ""
	_local_join_confirmed = false
	_selected_seat = ""
	_abandon_offer()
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
	var host := SessionHost.new(origin)
	_host = host
	add_child(host)
	%ConnectingWarning.visible = not host.is_secure()
	_connecting.present(host_name)
	_fetch(host)


func _fetch(host: SessionHost) -> void:
	var epoch := _epoch
	var enabled := OS.get_environment("COUCHCLIENT_SESSION_B") != "0"
	var installed := ["stream", "profile", "movement", "dragContinuity"] if enabled else ["stream"]
	var maximum := "B" if enabled and _preference != "C" else "C"
	if host.is_secure() and enabled and OS.get_environment("COUCHCLIENT_SESSION_A") != "0":
		installed.append("prediction")
		if _preference.is_empty() or _preference == "A":
			maximum = "A"
	var offer: Dictionary = await host.start(installed, maximum, func() -> bool: return epoch == _epoch)
	if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
		return
	if not offer.get("ok", false):
		match offer.get("error"):
			"legacy": return_to_hosts("Use the previous client or update the host.")
			"seat_unavailable": return_to_hosts("The host needs a seat choice before joining.")
			_: return_to_hosts("Cannot start a session. Check the address or update the host.")
		return
	_hosts.saved_hosts.remember(host.origin, _host_name)
	_offer = offer
	_offered_generation = offer.viewGeneration
	var show_picker: bool = offer.selected != "C" and _preference.is_empty()
	if not host.is_secure():
		show_picker = not _local_join_confirmed
	if show_picker:
		%LocalWarning.visible = not host.is_secure()
		%JoinPrediction.visible = offer.selected == "A"
		%JoinProfile.visible = offer.selected != "C"
		var lines := PackedStringArray()
		var selectable: Array = offer.available.slice(0, {"C": 1, "B": 2, "A": 3}[offer.selected])
		for layer: Dictionary in selectable:
			lines.append({"C": "Live view", "B": "Extra controls", "A": "Prediction"}[layer.layer])
			for feature: Dictionary in layer.features:
				lines.append("  • " + Layout.display_text(feature.label))
		for index in range(1, selectable.size()):
			lines.append(Layout.display_text(selectable[index].fallback))
		%List.text = "\n".join(lines)
		%Features.scroll_vertical = 0
		%Layers.show()
		_fit_layers()
		var primary: Button = {"A": %JoinPrediction, "B": %JoinProfile, "C": %JoinStream}[offer.selected]
		primary.grab_focus()
	else:
		_choose(offer.selected)


func _abandon_offer() -> void:
	if _profile != null:
		_profile.free()
		_profile = null
	_offer = {}
	%Layers.hide()
	if _offered_generation != 0 and is_instance_valid(_host):
		_host.core.call(&"call", "session_event", JSON.stringify({
			"viewGeneration": _offered_generation, "event": {"type": "disconnect"}}))
	_offered_generation = 0


func _fit_layers() -> void:
	if not %Layers.visible:
		return
	var area: Control = %Layers.get_node("SafeArea")
	Layout.fit_phone(%Layers, area)
	%Picker.size = Vector2(minf(480, area.size.x - 48), minf(500, area.size.y - 40))
	%Picker.position = (area.size - %Picker.size) / 2


func _choose(layer: String) -> void:
	if _offer.is_empty() or _suspended:
		return
	if not _host.is_secure():
		if layer == "A" or (layer == "B" and _offer.selected == "C"):
			return
		_local_join_confirmed = true
	var offer := _offer
	_offer = {}
	%Layers.hide()
	var epoch := _epoch
	var host := _host
	_preference = layer
	if layer != "C":
		_connecting.report("Loading controls…")
		var minor := int(offer.get("minor", 0))
		var data := await host.artifact("profile", offer.available[1], minor)
		if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
			return
		var active := Profile.new()
		if not active.start(offer.viewGeneration, data.get("bytes", PackedByteArray()),
				offer.get("dragContinuity", false), minor):
			active.free()
			active = null
		elif layer == "A":
			_connecting.report("Loading prediction…")
			# Cancelling an HTTPRequest does not resume the suspended coroutine.
			# Keep ownership explicit through cancellation and tree exit.
			_profile = active
			var guest := await host.artifact("predictor", offer.available[2])
			if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
				return
			if guest.has("error") or not active.enable_prediction(guest.bytes):
				_preference = "B"
				_connecting.report("Joining with extra controls…")
		_profile = active
	if not _selected_seat.is_empty() and (_profile == null or not _profile.has_seat(_selected_seat)):
		if _profile != null:
			_profile.free()
			_profile = null
		return_to_hosts("The selected seat is unavailable. Choose the host again.")
		return
	if _profile == null:
		_preference = "C"
	if offer.selected != _preference:
		var reply: Dictionary = host.core.call(&"call", "session_event", JSON.stringify({
			"viewGeneration": offer.viewGeneration, "event": {"type": "fallback", "layer": _preference}}))
		if not reply.get("ok", false):
			return_to_hosts("Cannot start live view.")
			return
		offer.selected = _preference
		if _preference == "C":
			_connecting.report("Joining with live view only…")
	_offered_generation = 0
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
	_attempt.seat_selected.connect(_switch_seat)
	_attempt.downgraded.connect(_downgraded)
	_attempt.prediction_disabled.connect(func(): _preference = "B")
	var active := _profile
	_profile = null
	_attempt.start(host, offer, _hosts.settings.player_name, active, _selected_seat)


func _downgraded() -> void:
	_preference = "C"
	_panel.close()
	_place_button()


func _switch_seat(id: String) -> void:
	_selected_seat = id
	_epoch += 1
	_drop_attempt()
	_connecting.present(_host_name)
	_retry(_host)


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
	var touch: float = _button.get_theme_constant("touch", "Couch")
	_button.size = _button.get_combined_minimum_size().max(Vector2(touch * 2, touch))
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
		_attempt.cancel_input()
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
	if not message.is_empty():
		return_to_hosts(message)
	elif _suspended:
		_drop_attempt()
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
			# A gamepad can report its B as Back too, and one press does one thing.
			if _panel.holds_back_button():
				return
			if _playing:
				back_requested.emit()
			elif _host != null:
				_leave()
		NOTIFICATION_APPLICATION_PAUSED:
			if _host == null or _suspended:
				return
			_epoch += 1
			_suspended = true
			_abandon_offer()
			if _attempt != null:
				_attempt.cancel_input()
				_attempt.event({"type": "disconnect"})
				if _suspended:
					_connecting.present(_host_name)
		NOTIFICATION_APPLICATION_RESUMED:
			if _suspended:
				_suspended = false
				_fetch(_host)
		NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE:
			_fit_layers()
			_place_button()


func _exit_tree() -> void:
	if _profile != null:
		_profile.free()
		_profile = null
