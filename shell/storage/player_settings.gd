extends RefCounted

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const PATH: String = "user://settings.json"
const MAX_NAME_LENGTH: int = 32

var player_name: String
var _default_name: String


func _init(model_name: String = OS.get_model_name()) -> void:
	var model: String = model_name.strip_edges()
	_default_name = "Couch player" if model.is_empty() or model == "GenericDevice" else trim_name(model)
	var file: FileAccess = FileAccess.open(PATH, FileAccess.READ)
	player_name = _default_name
	if file == null:
		return
	var data: Variant = JsonDocument.parse(file.get_buffer(file.get_length()))
	if data is Dictionary and data.get("player_name") is String:
		player_name = normalize(data["player_name"])


func normalize(value: String) -> String:
	var name: String = trim_name(value)
	return _default_name if name.is_empty() else name


func save_name(value: String) -> Error:
	var name: String = normalize(value)
	if name == player_name:
		return OK
	var temporary: String = PATH + ".tmp-" + Crypto.new().generate_random_bytes(16).hex_encode()
	var file: FileAccess = FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	var contents: String = JsonDocument.stringify({"player_name": name}) + "\n"
	var written: bool = file.store_string(contents)
	file.close()
	var result: Error = ERR_FILE_CANT_WRITE
	if written and FileAccess.get_file_as_string(temporary) == contents:
		result = AtomicFile.replace(temporary, PATH)
	if result == OK:
		player_name = name
	else:
		DirAccess.remove_absolute(temporary)
	return result


static func trim_name(value: String) -> String:
	return value.strip_edges().left(MAX_NAME_LENGTH).strip_edges()
