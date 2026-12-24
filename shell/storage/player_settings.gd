extends RefCounted

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const PATH: String = "user://settings.json"
const MAX_NAME_LENGTH: int = 32

var player_name: String
var keep_screen_on: bool = true
## Whether a host's shaders move.
var moving_effects: bool = true
var _default_name: String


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


func normalize(value: String) -> String:
	var name: String = trim_name(value)
	return _default_name if name.is_empty() else name


func save_name(value: String) -> Error:
	var name: String = normalize(value)
	if name == player_name:
		return OK
	return _save(name, keep_screen_on, moving_effects)


func save_keep_screen_on(on: bool) -> Error:
	if on == keep_screen_on:
		return OK
	return _save(player_name, on, moving_effects)


func save_moving_effects(on: bool) -> Error:
	if on == moving_effects:
		return OK
	return _save(player_name, keep_screen_on, on)


func _save(name: String, on: bool, moving: bool) -> Error:
	var contents: String = JsonDocument.stringify(
			{"player_name": name, "keep_screen_on": on, "moving_effects": moving}) + "\n"
	var result: Error = AtomicFile.write(PATH, contents.to_utf8_buffer())
	if result == OK:
		player_name = name
		keep_screen_on = on
		moving_effects = moving
	return result


static func trim_name(value: String) -> String:
	return value.strip_edges().left(MAX_NAME_LENGTH).strip_edges()
