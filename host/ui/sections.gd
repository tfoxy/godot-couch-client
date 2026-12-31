extends RefCounted
## Value shapes for update(). Unknown fields are ignored. An invalid known field rejects the
## section as a whole, so the visible state cannot mix two snapshots.

const HELP := [{"title": TYPE_STRING, "text": TYPE_STRING}]
const ACTION := {"id": TYPE_STRING, "text": TYPE_STRING}
const NOTICE_ACTION := {"id": TYPE_STRING, "text": TYPE_STRING, "main": TYPE_BOOL}
const PROBLEM := {
	"id": TYPE_STRING, "title": TYPE_STRING, "line": TYPE_STRING, "tone": TYPE_STRING,
	"text": TYPE_STRING, "advice": TYPE_STRING, "outcome": TYPE_STRING,
	"actions": [{"id": TYPE_STRING, "text": TYPE_STRING, "main": TYPE_BOOL, "busy": TYPE_BOOL}],
	"report": TYPE_BOOL, "dismiss": TYPE_BOOL,
}
const SHAPES := {
	"networks": {
		"chosen": TYPE_STRING, "entries": [{"id": TYPE_STRING, "kind": TYPE_STRING,
			"title": TYPE_STRING, "line": TYPE_STRING, "recommended": TYPE_BOOL, "warning": TYPE_STRING, "tip": TYPE_STRING}],
	},
	"ways": {
		"chosen": TYPE_STRING, "entries": [{"id": TYPE_STRING, "title": TYPE_STRING,
			"icon": TYPE_STRING, "state": TYPE_STRING, "line": TYPE_STRING, "enabled": TYPE_BOOL,
			"reason": TYPE_STRING, "setup": [TYPE_NIL, {"text": TYPE_STRING}]}],
	},
	"code": {
		"rows": [TYPE_STRING], "address": TYPE_STRING, "copy": TYPE_STRING,
		"message": TYPE_STRING, "action": [TYPE_NIL, ACTION], "title": TYPE_STRING, "text": TYPE_STRING,
	},
	"players": {
		"people": [{"id": TYPE_STRING, "name": TYPE_STRING, "icon": TYPE_STRING, "line": TYPE_STRING,
			"warn": TYPE_BOOL, "devices": [{"id": TYPE_STRING, "label": TYPE_STRING, "kind": TYPE_STRING,
				"line": TYPE_STRING, "step": TYPE_INT, "steps": TYPE_INT, "since_s": TYPE_FLOAT}]}],
		"problems": [PROBLEM], "solved": [PROBLEM], "dropped": TYPE_INT, "unreached": TYPE_BOOL,
	},
	"textures": {
		"available": TYPE_BOOL, "state": TYPE_STRING, "done": TYPE_INT, "total": TYPE_INT,
		"left": TYPE_INT, "failed": TYPE_INT, "phones": [{"name": TYPE_STRING, "kind": TYPE_STRING}],
	},
	"mods": {
		"available": TYPE_BOOL, "loaded": TYPE_INT, "total": TYPE_INT,
		"entries": [{"id": TYPE_STRING, "name": TYPE_STRING, "on": TYPE_BOOL, "locked": TYPE_BOOL,
			"line": TYPE_STRING}],
		"ask": [TYPE_NIL, {"text": TYPE_STRING, "names": [TYPE_STRING]}], "note": TYPE_STRING,
	},
	"couch_play": {
		"available": TYPE_BOOL, "mode": TYPE_STRING,
		"modes": [{"id": TYPE_STRING, "title": TYPE_STRING, "text": TYPE_STRING}],
	},
	"notices": [{"id": TYPE_STRING, "tone": TYPE_STRING, "title": TYPE_STRING,
		"text": TYPE_STRING, "actions": [NOTICE_ACTION]}],
}

var values: Dictionary = {}


func replace(section: String, value: Variant) -> bool:
	if not SHAPES.has(section):
		return false
	var invalid := _invalid_field(value, SHAPES[section], section)
	if not invalid.is_empty():
		push_warning("Host dialog: wrong type at " + invalid)
		return false
	values[section] = _known_fields(value, SHAPES[section])
	return true


## A one-element shape is an array of that shape. [TYPE_NIL, shape] is a nullable value.
static func _invalid_field(value: Variant, shape: Variant, path: String) -> String:
	if shape is Dictionary:
		if not value is Dictionary:
			return path
		for key in shape:
			if value.has(key):
				var invalid := _invalid_field(value[key], shape[key], path + "." + key)
				if not invalid.is_empty():
					return invalid
	elif shape is Array:
		if shape.size() == 2:
			return "" if value == null else _invalid_field(value, shape[1], path)
		if not (value is Array or (shape[0] is int and shape[0] == TYPE_STRING and value is PackedStringArray)):
			return path
		for index in value.size():
			var invalid := _invalid_field(value[index], shape[0], "%s[%d]" % [path, index])
			if not invalid.is_empty():
				return invalid
	elif shape == TYPE_INT:
		# JSON numbers are floats in Godot. Integer counters may arrive either way.
		if not (value is int or (value is float and is_finite(value) and floor(value) == value)):
			return path
	elif shape == TYPE_FLOAT:
		if not (value is int or (value is float and is_finite(value))):
			return path
	elif typeof(value) != shape:
		return path
	return ""


static func _known_fields(value: Variant, shape: Variant) -> Variant:
	if shape is Dictionary:
		var result: Dictionary = {}
		for key in shape:
			if value.has(key):
				result[key] = _known_fields(value[key], shape[key])
		return result
	if shape is Array:
		if shape.size() == 2:
			return null if value == null else _known_fields(value, shape[1])
		var result: Array = []
		for item in value:
			result.append(_known_fields(item, shape[0]))
		return result
	return value


# The preparation hint and benefits list use the same supported device kinds.
static func texture_devices(data: Dictionary) -> Array:
	return data.get("phones", []).filter(func(device: Dictionary) -> bool:
		return device.get("kind", "") in ["phone", "tablet"])
