extends RefCounted

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const PATH: String = "user://settings.json"
const MAX_NAME_LENGTH: int = 32
const PICTURE_RESOLUTIONS: Array[float] = [1.0, 0.75, 0.5]

## Session display strings are limited in UTF-8 bytes. Packs keep their own name.
const SESSION_NAME_BYTES := 256
static var _controls := RegEx.create_from_string(r"[\x{0000}-\x{001f}\x{007f}-\x{009f}]")
static var _edges := RegEx.create_from_string(r"^\p{Z}+|\p{Z}+$")

## Unsubmitted selection shared with Settings. Only explicit edits there are saved.
class JoinDraft:
	var player_name: String
	var auto_join: bool


var player_name: String
var session_name := ""
var auto_join := false
var extra_controls := true
var local_prediction := true
var keep_screen_on: bool = true
## Resolution of the picture on this device.
var picture_resolution := 1.0
## Motion on this device, independent of the host's settings.
var moving_effects: bool = true
var moving_particles: bool = true
var moving_background: bool = true
## The choice to hear the game, and its volume from 0 to 100.
var sound: bool = false
var sound_volume: int = 100
var _default_name: String
## A choice in effect is not in the file.
var _unwritten := false


func _init(model_name: String = OS.get_model_name()) -> void:
	var model: String = model_name.strip_edges()
	_default_name = "Couch player" if model.is_empty() or model == "GenericDevice" else trim_name(model)
	var file: FileAccess = FileAccess.open(PATH, FileAccess.READ)
	player_name = _default_name
	if file == null:
		return
	var data: Variant = JsonDocument.parse(file.get_buffer(file.get_length()))
	file.close()
	if data is Dictionary:
		if data.get("player_name") is String:
			player_name = normalize(data["player_name"])
		if data.get("session_name") is String:
			session_name = _session_text(data.session_name, false)
		elif not data.has("session_name") and player_name != _default_name:
			session_name = trim_session_name(player_name)
		for key: String in ["auto_join", "extra_controls", "local_prediction",
				"moving_effects", "moving_particles", "moving_background"]:
			if data.get(key) is bool:
				set(key, data[key])
		var resolution: Variant = data.get("picture_resolution")
		if (resolution is float or resolution is int) and float(resolution) in PICTURE_RESOLUTIONS:
			picture_resolution = float(resolution)
		if data.get("keep_screen_on") is bool:
			keep_screen_on = data["keep_screen_on"]
		if data.get("sound") is bool:
			sound = data["sound"]
		if data.get("sound_volume") is float or data.get("sound_volume") is int:
			sound_volume = clampi(roundi(data["sound_volume"]), 0, 100)
		# Record even an empty migration so a later change of model or pack name
		# cannot turn the old default into a join name.
		if not data.has("session_name") and data.get("player_name") is String:
			_unwritten = true
			_save({})


static func trim_session_name(value: String) -> String:
	return _session_text(value, true)


## A listed name may include spaces a host uses for an exact match.
static func _session_text(value: String, typed: bool) -> String:
	var text := _controls.sub(value.left(SESSION_NAME_BYTES), "", true)
	if typed:
		text = _edges.sub(text, "", true)
	var bytes := text.to_utf8_buffer()
	if bytes.size() > SESSION_NAME_BYTES:
		var end := SESSION_NAME_BYTES
		while (bytes[end] & 0xc0) == 0x80:
			end -= 1
		text = bytes.slice(0, end).get_string_from_utf8()
	var trimmed := _edges.sub(text, "", true)
	return trimmed if typed or trimmed.is_empty() else text


func save_listed_name(value: String) -> Error:
	return _keep({"session_name": _session_text(value, false)})


func save_session_name(value: String) -> Error:
	# Hosts and Settings also save on focus loss, even without an edit.
	return _keep({"session_name": value if value == session_name else trim_session_name(value)})


func save_auto_join(on: bool) -> Error:
	return _keep({"auto_join": on})


func save_extra_controls(on: bool) -> Error:
	return _keep({"extra_controls": on})


func save_local_prediction(on: bool) -> Error:
	return _keep({"local_prediction": on})


func preferred_layer() -> String:
	return ("A" if local_prediction else "B") if extra_controls else "C"


func normalize(value: String) -> String:
	var name: String = trim_name(value)
	return _default_name if name.is_empty() else name


func save_name(value: String) -> Error:
	return _save({"player_name": normalize(value)})


func save_keep_screen_on(on: bool) -> Error:
	return _save({"keep_screen_on": on})


func save_picture_resolution(value: float) -> Error:
	return _keep({"picture_resolution": value if value in PICTURE_RESOLUTIONS else 1.0})


func save_moving_effects(on: bool) -> Error:
	return _keep({"moving_effects": on})


func save_moving_particles(on: bool) -> Error:
	return _keep({"moving_particles": on})


func save_moving_background(on: bool) -> Error:
	return _keep({"moving_background": on})


func save_sound(on: bool) -> Error:
	return _keep({"sound": on})


func save_sound_volume(percent: int) -> Error:
	return _keep({"sound_volume": percent})


## Takes up `changes`, which are already in effect, even when the file cannot be written.
## The next change of any setting writes them too.
func _keep(changes: Dictionary) -> Error:
	var result: Error = _save(changes)
	if result != OK:
		_unwritten = true
		for key: String in changes:
			set(key, changes[key])
	return result


## Writes the file with `changes`, and takes them up once it is written.
func _save(changes: Dictionary) -> Error:
	var values := {"session_name": session_name, "auto_join": auto_join,
		"extra_controls": extra_controls, "local_prediction": local_prediction,
		"player_name": player_name, "keep_screen_on": keep_screen_on,
		"picture_resolution": picture_resolution,
		"moving_effects": moving_effects, "moving_particles": moving_particles,
		"moving_background": moving_background, "sound": sound, "sound_volume": sound_volume}
	var unchanged := values.merged(changes, true) == values
	if unchanged and not _unwritten:
		return OK
	var contents: String = JsonDocument.stringify(values.merged(changes, true)) + "\n"
	var result: Error = AtomicFile.write(PATH, contents.to_utf8_buffer())
	if result == OK:
		_unwritten = false
		for key: String in changes:
			set(key, changes[key])
	# Another setting's failed write refuses nothing here.
	return OK if unchanged else result


static func trim_name(value: String) -> String:
	return value.strip_edges().left(MAX_NAME_LENGTH).strip_edges()
