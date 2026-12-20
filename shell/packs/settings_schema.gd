extends RefCounted
## Shared validation for signed schemas and saved values.

const COMMON_FIELDS: Array[String] = ["key", "type", "label", "default"]
const METADATA_FIELDS: Array[String] = ["group", "impact", "scope", "applies", "platforms", "help", "visibleWhen"]
const GROUPS: Array[String] = ["performance", "display", "controls", "sound", "advanced"]
const IMPACTS: Array[String] = ["fps", "delay", "sharpness", "battery"]
const PLATFORMS: Array[String] = ["native", "web"]
const MAX_STEPS: int = 1000
# Allow the floating-point error from decimal steps such as 0.1 + 0.2.
const STEP_TOLERANCE: float = 0.000000001
# Allow a few representable values of roundoff after decoding a saved decimal.
const RANGE_VALUE_RELATIVE_TOLERANCE: float = 8.881784197001252e-16
const RANGE_VALUE_STEP_TOLERANCE: float = 0.001

static var _key_pattern: RegEx = RegEx.create_from_string(r"\A[a-z][a-z0-9_]{0,31}\z")


static func valid(schema: Variant) -> bool:
	return valid_settings(schema, 2)


static func valid_settings(schema: Variant, format: Variant = 2) -> bool:
	if format not in [2, 3] or not schema is Array or schema.size() > (32 if format == 2 else 64):
		return false
	var seen: Dictionary[String, Dictionary] = {}
	for item: Variant in schema:
		if not item is Dictionary or not item.has_all(COMMON_FIELDS):
			return false
		var key: Variant = item["key"]
		if not key is String or _key_pattern.search(key) == null or seen.has(key) \
				or not _short_string(item["label"], 64):
			return false
		var required: Array[String] = COMMON_FIELDS.duplicate()
		match item["type"]:
			"bool":
				pass
			"enum":
				required.append("options")
				if not _valid_options(item.get("options")):
					return false
			"range":
				required.append_array(["min", "max", "step"])
				if not _valid_range(item):
					return false
			_:
				return false
		if format == 2:
			if item.size() != required.size():
				return false
		else:
			for field: Variant in item:
				if not field is String or (field not in required and field not in METADATA_FIELDS):
					return false
			if not _valid_metadata(item, seen):
				return false
		if not accepts(item, item["default"]):
			return false
		seen[key] = item
	return true


static func _valid_metadata(item: Dictionary, seen: Dictionary[String, Dictionary]) -> bool:
	var group: Variant = item.get("group", "performance")
	if not group is String or group not in GROUPS \
			or item.get("scope", "device") not in ["device", "host"] \
			or item.get("applies", "session") not in ["live", "reconnect", "session"]:
		return false
	if item.has("impact") and not _valid_choices(item["impact"], IMPACTS):
		return false
	if item.has("platforms") and not _valid_choices(item["platforms"], PLATFORMS):
		return false
	if item.has("help") and not _short_string(item["help"], 200):
		return false
	if item.has("visibleWhen"):
		var rule: Variant = item["visibleWhen"]
		if not rule is Dictionary or rule.size() != 2 or not rule.has_all(["key", "equals"]) \
				or not rule["key"] is String or not seen.has(rule["key"]):
			return false
		var dependency: Dictionary = seen[rule["key"]]
		if not accepts(dependency, rule["equals"]):
			return false
		for platform: String in item.get("platforms", PLATFORMS):
			if not supports_platform(dependency, platform):
				return false
	return true


static func _valid_choices(choices: Variant, allowed: Array[String]) -> bool:
	if not choices is Array or choices.is_empty() or choices.size() > allowed.size():
		return false
	var seen: Dictionary[String, bool] = {}
	for choice: Variant in choices:
		if not choice is String or choice not in allowed or seen.has(choice):
			return false
		seen[choice] = true
	return true


static func supports_platform(item: Dictionary, platform: String) -> bool:
	return platform in item.get("platforms", PLATFORMS)


static func valid_presets(presets: Variant, schema: Variant) -> bool:
	if not presets is Array or presets.size() > 6 or not valid_settings(schema, 3):
		return false
	var items: Dictionary[String, Dictionary] = {}
	for item: Dictionary in schema:
		items[item["key"]] = item
	var seen: Dictionary[String, bool] = {}
	for preset: Variant in presets:
		if not preset is Dictionary or not preset.has_all(["id", "label", "values"]) \
				or preset.size() != (4 if preset.has("hint") else 3):
			return false
		var id: Variant = preset["id"]
		if not id is String or _key_pattern.search(id) == null or seen.has(id) \
				or not _short_string(preset["label"], 24):
			return false
		if preset.has("hint") and not _short_string(preset["hint"], 32):
			return false
		var values: Variant = preset["values"]
		if not values is Dictionary or values.is_empty() or values.size() > 64:
			return false
		for key: Variant in values:
			if not key is String or not items.has(key) or not accepts(items[key], values[key]):
				return false
		seen[id] = true
	return true


static func accepts(item: Dictionary, value: Variant) -> bool:
	match item["type"]:
		"bool":
			return value is bool
		"enum":
			if value is String:
				for option: Dictionary in item["options"]:
					if option["value"] == value:
						return true
		"range":
			if not _number(value) or value < item["min"] or value > item["max"]:
				return false
			var ticks: float = range_ticks(item, value)
			if not is_finite(ticks):
				return false
			var nearest: float = roundf(ticks)
			if nearest < 0.0 or nearest > range_last_tick(item):
				return false
			if absf(ticks - nearest) <= STEP_TOLERANCE:
				return true
			# Subtracting a large minimum can lose precision. Compare with the value
			# the slider would actually save at the nearest selectable tick.
			var candidate: float = range_value(item, nearest)
			var magnitude: float = maxf(absf(value), absf(item["min"]))
			var tolerance: float = minf(magnitude * RANGE_VALUE_RELATIVE_TOLERANCE,
				item["step"] * RANGE_VALUE_STEP_TOLERANCE)
			return absf(value - candidate) <= tolerance
	return false


static func range_ticks(item: Dictionary, value: float) -> float:
	var start: float = item["min"]
	var step: float = item["step"]
	var offset: float = value - start
	return offset / step if is_finite(offset) else value / step - start / step


static func range_last_tick(item: Dictionary) -> float:
	var ticks: float = range_ticks(item, item["max"])
	var nearest: float = roundf(ticks)
	return nearest if absf(ticks - nearest) <= STEP_TOLERANCE else floorf(ticks)


static func range_value(item: Dictionary, ticks: float) -> float:
	var start: float = item["min"]
	var step: float = item["step"]
	var offset: float = ticks * step
	var value: float = start + offset if is_finite(offset) else (ticks + start / step) * step
	return clampf(value, start, item["max"])


static func _valid_range(item: Dictionary) -> bool:
	for key: String in ["min", "max", "step"]:
		if not _number(item.get(key)):
			return false
	return item["min"] < item["max"] and item["step"] > 0 \
		and range_ticks(item, item["max"]) <= MAX_STEPS + STEP_TOLERANCE


static func _valid_options(options: Variant) -> bool:
	if not options is Array or options.is_empty() or options.size() > 16:
		return false
	var seen: Dictionary[String, bool] = {}
	for option: Variant in options:
		if not option is Dictionary or option.size() != 2 \
				or not _short_string(option.get("value"), 32) \
				or not _short_string(option.get("label"), 64) or seen.has(option["value"]):
			return false
		seen[option["value"]] = true
	return true


static func _short_string(value: Variant, limit: int) -> bool:
	return value is String and value.length() >= 1 and value.length() <= limit


static func _number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))
