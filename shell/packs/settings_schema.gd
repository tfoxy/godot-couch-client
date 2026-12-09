extends RefCounted
## Shared validation for signed schemas and saved values.

const COMMON_FIELDS: Array[String] = ["key", "type", "label", "default"]
const MAX_STEPS: int = 1000
# Allow the floating-point error from decimal steps such as 0.1 + 0.2.
const STEP_TOLERANCE: float = 0.000000001
# Allow a few representable values of roundoff after decoding a saved decimal.
const RANGE_VALUE_RELATIVE_TOLERANCE: float = 8.881784197001252e-16

static var _key_pattern: RegEx = RegEx.create_from_string(r"\A[a-z][a-z0-9_]{0,31}\z")


static func valid(schema: Variant) -> bool:
	if not schema is Array or schema.size() > 32:
		return false
	var seen: Dictionary[String, bool] = {}
	for item: Variant in schema:
		if not item is Dictionary or not item.has_all(COMMON_FIELDS):
			return false
		var key: Variant = item["key"]
		if not key is String or _key_pattern.search(key) == null or seen.has(key) \
				or not _short_string(item["label"], 64):
			return false
		match item["type"]:
			"bool":
				if item.size() != 4:
					return false
			"enum":
				if item.size() != 5 or not _valid_options(item.get("options")):
					return false
			"range":
				if item.size() != 7 or not _valid_range(item):
					return false
			_:
				return false
		if not accepts(item, item["default"]):
			return false
		seen[key] = true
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
			if not _number(value):
				return false
			var ticks: float = range_ticks(item, value)
			if not is_finite(ticks):
				return false
			var nearest: float = roundf(ticks)
			if value >= item["min"] and value <= item["max"] and absf(ticks - nearest) <= STEP_TOLERANCE:
				return true
			# Subtracting a large minimum can lose precision. Compare with the value
			# the slider would actually save at the nearest selectable tick.
			var candidate: float = range_value(item, clampf(nearest, 0.0, range_last_tick(item)))
			var magnitude: float = maxf(absf(value), absf(item["min"]))
			return absf(value - candidate) <= magnitude * RANGE_VALUE_RELATIVE_TOLERANCE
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
