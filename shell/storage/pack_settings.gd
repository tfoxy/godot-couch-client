extends RefCounted

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")

const PATH: String = "user://pack-settings/%s.json"


static func load_values(pack_id: String, schema: Array) -> Dictionary:
	var file: FileAccess = FileAccess.open(PATH % pack_id, FileAccess.READ)
	var stored: Variant = null
	if file != null:
		stored = JsonDocument.parse(file.get_buffer(file.get_length()))
	return resolve(schema, stored if stored is Dictionary else {})


static func resolve(schema: Array, stored: Dictionary) -> Dictionary:
	var values: Dictionary = {}
	for item: Dictionary in schema:
		if not SettingsSchema.supports_platform(item, "native"):
			continue
		var key: String = item["key"]
		var value: Variant = stored.get(key)
		values[key] = value if SettingsSchema.accepts(item, value) else item["default"]
	return values


static func values_match(item: Dictionary, value: Variant, expected: Variant) -> bool:
	if item["type"] != "range":
		return value == expected
	# A decimal step selected by the slider can differ from its JSON value by a few bits.
	var last: float = SettingsSchema.range_last_tick(item)
	var actual_tick: float = clampf(roundf(SettingsSchema.range_ticks(item, value)), 0.0, last)
	var expected_tick: float = clampf(roundf(SettingsSchema.range_ticks(item, expected)), 0.0, last)
	return actual_tick == expected_tick


static func save(pack_id: String, values: Dictionary) -> Error:
	var fields: PackedStringArray = []
	for key: String in values:
		var value: Variant = values[key]
		# Godot's regular JSON writer rounds very small numbers to zero.
		var encoded: String = String.num_scientific(value) if value is float else JsonDocument.stringify(value)
		fields.append(JsonDocument.stringify(key) + ":" + encoded)
	return AtomicFile.write(PATH % pack_id, ("{" + ",".join(fields) + "}\n").to_utf8_buffer())
