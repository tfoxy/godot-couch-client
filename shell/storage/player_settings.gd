extends RefCounted

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const PATH: String = "user://settings.json"
const MAX_NAME_LENGTH: int = 32

var player_name: String
var keep_screen_on: bool = true
## Whether a host's shaders move.
var moving_effects: bool = true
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
	if data is Dictionary:
		if data.get("player_name") is String:
			player_name = normalize(data["player_name"])
		if data.get("keep_screen_on") is bool:
			keep_screen_on = data["keep_screen_on"]
		if data.get("moving_effects") is bool:
			moving_effects = data["moving_effects"]
		if data.get("sound") is bool:
			sound = data["sound"]
		if data.get("sound_volume") is float or data.get("sound_volume") is int:
			sound_volume = clampi(roundi(data["sound_volume"]), 0, 100)


func normalize(value: String) -> String:
	var name: String = trim_name(value)
	return _default_name if name.is_empty() else name


func save_name(value: String) -> Error:
	return _save({"player_name": normalize(value)})


func save_keep_screen_on(on: bool) -> Error:
	return _save({"keep_screen_on": on})


func save_moving_effects(on: bool) -> Error:
	return _keep({"moving_effects": on})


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
	var values := {"player_name": player_name, "keep_screen_on": keep_screen_on,
		"moving_effects": moving_effects, "sound": sound, "sound_volume": sound_volume}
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
