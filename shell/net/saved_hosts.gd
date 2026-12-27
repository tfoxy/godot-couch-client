extends RefCounted
## Most recently used host origins for the shell's hosts screen.

const JsonDocument = preload("json_document.gd")
const HostOrigin = preload("host_origin.gd")
const HostMessages = preload("host_messages.gd")
const PATH: String = "user://hosts.json"
const SESSION_PATH: String = "user://session-hosts.json"
const MAX_ENTRIES: int = 20

var _entries: Array[Dictionary] = []
var _layered: bool
var _path: String


func _normalize(origin: String) -> String:
	return HostOrigin.session_origin(origin) if _layered else HostOrigin.normalize(origin)


func _init(layered: bool = false) -> void:
	_layered = layered
	_path = SESSION_PATH if layered else PATH
	_entries = _load()


func list() -> Array[Dictionary]:
	return _entries.duplicate(true)


## `id` is the host's identifier where one was heard. Without one, the entry of this origin
## keeps the one it had.
func remember(origin: String, host_name: String, id := "") -> void:
	var normalized: String = _normalize(origin)
	if normalized.is_empty():
		return
	var entries: Array[Dictionary] = _entries.duplicate()
	var entry := {
		"origin": normalized, "name": host_name, "last_used_unix": int(Time.get_unix_time_from_system()),
	}
	if not HostMessages.valid_id(id):
		id = ""
		for saved: Dictionary in entries:
			if saved.origin == normalized:
				id = saved.get("id", "")
	if not id.is_empty():
		entry.id = id
	_remove_origin(entries, normalized)
	entries.push_front(entry)
	if entries.size() > MAX_ENTRIES:
		entries.pop_back()
	_save(entries)


func forget(origin: String) -> void:
	var normalized: String = _normalize(origin)
	var entries: Array[Dictionary] = _entries.duplicate()
	if _remove_origin(entries, normalized):
		_save(entries)


func _remove_origin(entries: Array[Dictionary], origin: String) -> bool:
	for index: int in entries.size():
		if entries[index].origin == origin:
			entries.remove_at(index)
			return true
	return false


func _load() -> Array[Dictionary]:
	var file: FileAccess = FileAccess.open(_path, FileAccess.READ)
	if file == null and FileAccess.get_open_error() == ERR_FILE_NOT_FOUND:
		# Windows can be interrupted after removing the old destination.
		file = FileAccess.open(_path + ".bak", FileAccess.READ)
		if file == null and FileAccess.get_open_error() == ERR_FILE_NOT_FOUND:
			return []
	if file != null:
		var length: int = file.get_length()
		var bytes: PackedByteArray = file.get_buffer(length)
		var data: Variant = JsonDocument.parse(bytes) if bytes.size() == length else null
		if data is Array:
			var entries: Array[Dictionary] = []
			var seen: Dictionary[String, bool] = {}
			for entry: Variant in data:
				var origin: String = _origin_from_entry(entry)
				if origin.is_empty() or seen.has(origin) or entries.size() == MAX_ENTRIES:
					break
				seen[origin] = true
				var saved := {
					"origin": origin, "name": entry.name, "last_used_unix": int(entry.last_used_unix),
				}
				# An entry with an unusable `id` is still a host.
				if HostMessages.valid_id(entry.get("id")):
					saved.id = entry.id
				entries.append(saved)
			if entries.size() == data.size():
				return entries
	print("[saved hosts] cannot read host list, starting with an empty list")
	return []


func _origin_from_entry(entry: Variant) -> String:
	if not entry is Dictionary or not entry.get("origin") is String or not entry.get("name") is String:
		return ""
	var used: Variant = entry.get("last_used_unix")
	if not used is float or not is_finite(used) or used != floorf(used) \
			or used < 0 or used >= 9223372036854775808.0:
		return ""
	return _normalize(entry.origin)


func _save(entries: Array[Dictionary]) -> void:
	var error: Error = _write_entries(entries)
	if error == OK:
		_entries = entries
	else:
		print("[saved hosts] cannot write host list (%d)" % error)


func _write_entries(entries: Array[Dictionary]) -> Error:
	var payload: PackedByteArray = (JsonDocument.stringify(entries) + "\n").to_utf8_buffer()
	var file: FileAccess = FileAccess.open(_path + ".tmp", FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	var written: bool = file.store_buffer(payload)
	file.flush()
	var error: Error = file.get_error()
	file.close()
	if not written and error == OK:
		error = ERR_FILE_CANT_WRITE
	if error == OK:
		# A buffered write can report success even when the final flush is short.
		file = FileAccess.open(_path + ".tmp", FileAccess.READ)
		if file == null or file.get_length() != payload.size() or file.get_buffer(payload.size()) != payload:
			error = ERR_FILE_CANT_WRITE
		if file != null:
			file.close()
	if error == OK and OS.has_feature("windows") and FileAccess.file_exists(_path):
		# Godot 4.5.1 removes an existing Windows destination before a move.
		# Move it to a recovery path first to preserve it across interruptions.
		error = DirAccess.rename_absolute(_path, _path + ".bak")
	if error == OK:
		error = DirAccess.rename_absolute(_path + ".tmp", _path)
	if error != OK:
		DirAccess.remove_absolute(_path + ".tmp")
	elif FileAccess.file_exists(_path + ".bak"):
		DirAccess.remove_absolute(_path + ".bak")
	return error
