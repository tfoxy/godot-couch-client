extends Node
## One seat's sound in an attempt: when the host is asked for it, the records that
## turn it on and off, the track that plays it and why it does not play. Nothing
## here ends the attempt, and neither token is logged or shown.

## The line for the player, or what can be heard, has changed.
signal changed
## A record for the host.
signal asked(on: bool)

const Track = preload("res://shell/render_stream/rs_audio_track.gd")

const NOT_OFFERED := "This host does not send sound."
const OWN_SCREEN := "No sound here: this is the host's own screen."
const NOT_HERE := "This version of the app cannot play sound on this connection."
const UNAVAILABLE := "The host cannot send sound now. Turn Sound off and on to try again."
const LOST := "The sound connection was lost. Turn Sound off and on to try again."
## The track's connect timeout.
const CONNECT_MS := 5000

## The adapter's class. A shell without it cannot play sound.
static var adapter_class := &"RsAudioTrack"
## The node that plays a track. Tests stand in for it here.
static var track_script: GDScript = Track

## The host offered sound and this shell asked for it.
var offered := false
## The player's choice. At a volume of 0 the host is asked as if it were off.
var wanted := false
## The player's volume, 0 to 100.
var volume := 100
var _described := false
## The track's credential and the stream's view token, from the descriptor.
var _credential := ""
var _view_token := ""
## Where the track connects, from the opening of the picture's connection: `url`, with
## `hashes` and `prefix` over WebTransport, or `resource_base` over a WebSocket.
var _address := {}
var _relayed := false
## The host's last state.
var _host := "off"
## The record the host has not answered yet: "on", "off" or "".
var _unanswered := ""
## The player's newest wish to hear has not been asked of the host.
var _fresh := false
## Why the last try ended: UNAVAILABLE, LOST or "".
var _failure := ""
## Made when the host first answers `on`.
var _track: Track
var _open := false
var _ended := false


static func can_play() -> bool:
	if OS.get_environment("COUCHCLIENT_AUDIO") == "0":
		return false
	# The adapter library is not loaded by itself, and its class is not there before it is.
	return RsRustApplier.load_core(RsRustApplier.DEFAULT_EXTENSION).is_empty() \
			and ClassDB.class_exists(adapter_class)


## Takes up the stream's descriptor. The host's own screen has no track.
func describe(descriptor: Dictionary) -> void:
	_described = true
	var audio: Variant = descriptor.get("audio")
	if audio is Dictionary:
		_credential = audio.token
		_view_token = descriptor.token
	changed.emit()


## The stream's connection opened over WebTransport. `address` is the track's `url`,
## `hashes` and `prefix`.
func use_web_transport(address: Dictionary) -> void:
	_connect(address)


## The stream goes over the relay, whose connection is not open yet.
func use_relay() -> void:
	_relayed = true
	changed.emit()


## The stream's connection opened over the relay's WebSocket. `url` and `resource_base`
## are the relay descriptor's.
func use_web_socket(url: String, resource_base: String) -> void:
	if _has_web_socket():
		_connect({"url": url, "resource_base": resource_base})


func _connect(address: Dictionary) -> void:
	_address = address
	_advance()
	changed.emit()


## An older adapter's track connects over WebTransport alone.
static func _has_web_socket() -> bool:
	return ClassDB.class_has_method(adapter_class, &"open_websocket")


## The certificate authorities the track trusts for `url`, as PEM text: for `wss` the
## ones Godot verifies the picture's connection with. "" is the adapter's built-in list.
static func _authorities(url: String) -> String:
	if not url.begins_with("wss://"):
		return ""
	var bundle: String = ProjectSettings.get_setting_with_override("network/tls/certificate_bundle_override")
	return OS.get_system_ca_certificates() if bundle.is_empty() else FileAccess.get_file_as_string(bundle)


func wish(on: bool) -> void:
	if on == wanted:
		return
	wanted = on
	_wish_changed()


## A volume of 0 is Sound off for the host, so that it sends no sound, and one raised
## from 0 is a new wish. The choice and the volume stay as the player set them.
func set_volume(percent: int) -> void:
	var silent := volume == 0
	volume = percent
	if _track != null:
		_track.set_volume(volume / 100.0)
	if wanted and silent != (volume == 0):
		_wish_changed()


## The host's `audio` record.
func answer(state: String) -> void:
	if _ended:
		return
	# `off` is answered by `off` alone: this one came unasked.
	if _unanswered == "off" and state == "unavailable":
		return
	# Unasked, with no record outstanding: the wish is not asked over it.
	if state == "unavailable" and _unanswered.is_empty():
		_fresh = false
	_unanswered = ""
	_host = state
	if state == "on":
		_failure = ""
	else:
		_close()
		if state == "unavailable":
			_failure = UNAVAILABLE
	_advance()
	changed.emit()


func poll() -> void:
	if _open and _track.state() == Track.GIVEN_UP:
		_give_up()


## Closes the track for good: the session is ending.
func stop() -> void:
	_ended = true
	_close()


## What the player is told. Nothing while their choice is off or the volume is 0.
func reason() -> String:
	if not _hears():
		return ""
	if not offered:
		return NOT_OFFERED
	if not _described:
		return ""
	if _credential.is_empty():
		return OWN_SCREEN
	if _relayed and not _has_web_socket():
		return NOT_HERE
	return _failure


## Whether the player wishes to hear: the switch is on and the volume above 0.
func _hears() -> bool:
	return wanted and volume > 0


func _wish_changed() -> void:
	_fresh = _hears()
	_failure = ""
	if not _hears():
		_close()
	_advance()
	changed.emit()


## Plays when the player wishes it and the host says `on`, and otherwise sends what
## brings the host to the wish. At most one record is unanswered at a time, and `on`
## is sent only while the host's last state is another.
func _advance() -> void:
	if _ended or _credential.is_empty() or _address.is_empty() or not _unanswered.is_empty():
		return
	if not _hears():
		if _host == "on":
			_ask(false)
	elif _host == "on":
		_fresh = false
		if _failure.is_empty() and not _open:
			_play()
	elif _fresh:
		_fresh = false
		_failure = ""
		_ask(true)


func _ask(on: bool) -> void:
	_unanswered = "on" if on else "off"
	asked.emit(on)


func _play() -> void:
	if _track == null:
		_track = track_script.new()
		_track.set_volume(volume / 100.0)
		add_child(_track)
	var refused: String
	if _address.has("hashes"):
		refused = _track.open(_address.url, _address.hashes, CONNECT_MS, _address.prefix, _credential, _view_token)
	else:
		# By name: the script of an older adapter's track lacks the method.
		refused = _track.call(&"open_websocket", _address.url, _address.resource_base, CONNECT_MS,
				_authorities(_address.url), _credential, _view_token)
	if refused.is_empty():
		_open = true
	else:
		_give_up()


## The track will not try again. The host is told to stop, and the player's choice stays.
func _give_up() -> void:
	_close()
	_failure = LOST
	_ask(false)
	changed.emit()


func _close() -> void:
	if _open:
		_open = false
		_track.close()
