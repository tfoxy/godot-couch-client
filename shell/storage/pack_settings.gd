extends RefCounted
## Native storage and the shared core's settings session.

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")

const PATH: String = "user://pack-settings/%s.json"

var core: RefCounted
var _pack_id: String
var _definition: Dictionary


func _init(pack_id: String, manifest: Dictionary) -> void:
	_pack_id = pack_id
	_definition = definition(manifest)
	core = new_core()
	_call(core, "settings_start", _input(_definition, _load_stored(pack_id, core)))


static func definition(manifest: Dictionary) -> Dictionary:
	var format: int = manifest.get("format", 2)
	return {"format": format, "settings": manifest["settings"],
		"presets": manifest["presets"] if format == 3 else []}.duplicate(true)


static func new_core() -> RefCounted:
	return ClassDB.instantiate(&"CouchCore") as RefCounted


static func _load_stored(pack_id: String, handle: RefCounted = null) -> Dictionary:
	var file: FileAccess = FileAccess.open(PATH % pack_id, FileAccess.READ)
	if file == null:
		return {}
	var bytes: PackedByteArray = file.get_buffer(file.get_length())
	var stored: Variant
	if ClassDB.class_exists(&"CouchCore"):
		# Keep the file limits and reject malformed UTF-8 before converting to String.
		var raw: String = bytes.get_string_from_ascii()
		if raw.length() != bytes.size() or JsonDocument._utf8.search(raw) == null \
				or not JsonDocument._nesting_within_limit(bytes):
			return {}
		var text: String = bytes.get_string_from_utf8()
		if JsonDocument._nul_escape.search(text) != null or JsonDocument._long_integer.search(text) != null:
			return {}
		if handle == null:
			handle = new_core()
		stored = handle.call(&"parse_json", text)
	else:
		stored = JsonDocument.parse(bytes)
	if not stored is Dictionary:
		return {}
	# Settings are scalars. Other types and non-finite numbers resolve to defaults.
	var values: Dictionary = {}
	for key: String in stored:
		var value: Variant = stored[key]
		if value is bool or value is String or value is int or (value is float and is_finite(value)):
			values[key] = value
	return values


static func _input(manifest: Dictionary, stored: Dictionary) -> Dictionary:
	return manifest.merged({"platform": "native", "saved": stored})


static func load_values(pack_id: String, schema: Array, format: int = 2, presets: Array = []) -> Dictionary:
	return resolve(schema, _load_stored(pack_id), format, presets)


static func resolve(schema: Array, stored: Dictionary, format: int = 2, presets: Array = []) -> Dictionary:
	var manifest: Dictionary = {"format": format, "settings": schema, "presets": presets}
	var values: Dictionary = _call(new_core(), "resolve", _input(manifest, stored)).get("saved", {})
	# coreApi 1 exposed all JSON numbers as floats, including whole range steps.
	for key: String in values:
		if values[key] is int:
			values[key] = float(values[key])
	return values


func state() -> Dictionary:
	return _call(core, "settings_state", {})


func edit(method: String, input: Dictionary) -> Dictionary:
	# Validate on a separate session so a failed disk write cannot change the
	# running session's effective values, pending edits or other core state.
	var trial: RefCounted = new_core()
	var started: Dictionary = _call(trial, "settings_start", _input(_definition, state().get("saved", {})))
	if not started.get("ok", false):
		return started
	var result: Dictionary = _call(trial, method, input)
	if not result.get("ok", false):
		return result
	var saved: Dictionary = _call(trial, "settings_state", {})["saved"]
	if save(_pack_id, saved) != OK:
		return {"ok": false, "error": "save_failed"}
	# Both sessions have identical immutable definitions. The core validates
	# edits independently of the effective values and activation queues.
	return _call(core, method, input)


func begin_reconnect() -> Dictionary:
	return _call(core, "begin_reconnect", {}).get("reconnect", {})


func set_health_hints(hints: Dictionary) -> Dictionary:
	# Validate against the session's original manifest. The shared core filters
	# the declared presets against the current settings on every snapshot.
	var preset_ids: Array[String] = []
	for preset: Dictionary in _definition["presets"]:
		preset_ids.append(preset["id"])
	for metric: Variant in hints:
		if not metric is String or metric not in ["fps", "network", "game", "input"]:
			return {"ok": false, "error": "invalid_metric"}
		var ids: Variant = hints[metric]
		if not ids is Array:
			return {"ok": false, "error": "invalid_preset_ids"}
		for id: Variant in ids:
			if not id is String:
				return {"ok": false, "error": "invalid_preset_ids"}
			if not preset_ids.has(id):
				return {"ok": false, "error": "unknown_preset"}
	return _call(core, "set_health_hints", {"hints": hints})


static func _call(handle: RefCounted, method: String, input: Dictionary) -> Dictionary:
	var encoded: String = _encode_json(input)
	if encoded.is_empty():
		return {"ok": false, "error": "invalid_json"}
	var result: Dictionary = handle.call(&"call", method, encoded)
	if result.has("error"):
		result["ok"] = false
	return result


static func save(pack_id: String, values: Dictionary) -> Error:
	var encoded: String = _encode_json(values)
	if encoded.is_empty():
		return ERR_INVALID_DATA
	return AtomicFile.write(PATH % pack_id, (encoded + "\n").to_utf8_buffer())


static func _encode_json(value: Variant, depth: int = 0) -> String:
	# Godot's regular JSON writer rounds very small numbers to zero. Preserve
	# the full numeric value and reject non-JSON values instead of coercing them.
	if depth > JsonDocument.MAX_DEPTH:
		return ""
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return JsonDocument.stringify(value)
		TYPE_FLOAT:
			return String.num_scientific(value) if is_finite(value) else ""
		TYPE_ARRAY:
			var elements: PackedStringArray = []
			for element: Variant in value:
				var encoded: String = _encode_json(element, depth + 1)
				if encoded.is_empty():
					return ""
				elements.append(encoded)
			return "[" + ",".join(elements) + "]"
		TYPE_DICTIONARY:
			var fields: PackedStringArray = []
			for key: Variant in value:
				if not key is String:
					return ""
				var encoded: String = _encode_json(value[key], depth + 1)
				if encoded.is_empty():
					return ""
				fields.append(JsonDocument.stringify(key) + ":" + encoded)
			return "{" + ",".join(fields) + "}"
	return ""
