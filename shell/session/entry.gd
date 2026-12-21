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

var _host: SessionHost
var _playing: bool = false
var _consumed: Dictionary = {}
@onready var _hosts: HostsScreen = $HostsScreen
@onready var _connecting: ConnectingView = $ConnectingView


func _ready() -> void:
	_hosts.layered = true
	_hosts.settings = PlayerSettings.new()
	_hosts.saved_hosts = SavedHosts.new(true)
	_hosts.host_selected.connect(_connect_host)
	_connecting.cancelled.connect(return_to_hosts.bind(""))
	_hosts.present("")


func return_to_hosts(reason: String) -> void:
	_playing = false
	_consumed.clear()
	if _host != null:
		_host.queue_free()
		_host = null
	_connecting.hide()
	_hosts.present(reason)


func _connect_host(origin: String, host_name: String) -> void:
	if _host != null:
		return
	_hosts.dismiss()
	_connecting.present(host_name)
	var host := SessionHost.new(origin)
	_host = host
	add_child(host)
	var offer: Dictionary = await host.start()
	if not is_instance_valid(host) or host != _host:
		return
	if not offer.get("ok", false):
		match offer.get("error"):
			"legacy": return_to_hosts("Use the previous client or update the host.")
			"seat_unavailable": return_to_hosts("The host needs a seat choice before joining.")
			_: return_to_hosts("Cannot start a session. Check the address or update the host.")
		return
	_hosts.saved_hosts.remember(origin, host_name)
	_connecting.hide()
	if session_ready.get_connections().is_empty():
		return_to_hosts("Host supports stream sessions.")
		return
	_playing = true
	session_ready.emit(host, offer)


func _input(event: InputEvent) -> void:
	if not _playing or OS.has_feature("mobile") or not event is InputEventKey:
		return
	var key: Key = event.keycode
	if _consumed.has(key):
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


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_consumed.clear()
	elif what == NOTIFICATION_WM_GO_BACK_REQUEST and _playing:
		back_requested.emit()
