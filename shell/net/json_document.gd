extends RefCounted
## Strict JSON decoding for network replies and saved hosts.

const MAX_DEPTH: int = 16

# Godot's JSON parser also accepts inputs such as trailing commas. Check the
# datagram against the JSON grammar before decoding its fields.
const JSON_STRING: String = r'"(?:[^"\\\x00-\x1f]++|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*+"'
const JSON_INTEGER: String = r"-?(?:0|[1-9][0-9]*)"
const JSON_NUMBER_SUFFIX: String = r"(?:\.[0-9]+(?:[eE][+-]?[0-9]+)?|[eE][+-]?[0-9]+)"
const JSON_GRAMMAR: String = r"""(?x)
	(?(DEFINE)
		(?<ws> [\x20\t\r\n]*+ )
		(?<member> STRING (?&ws) : (?&ws) (?&value) )
		(?<object> \{ (?&ws) (?: (?&member) (?: (?&ws) , (?&ws) (?&member) )* (?&ws) )? \} )
		(?<array> \[ (?&ws) (?: (?&value) (?: (?&ws) , (?&ws) (?&value) )* (?&ws) )? \] )
		(?<value> STRING | INTEGER SUFFIX? | true | false | null | (?&object) | (?&array) )
	)
	\A (?&ws) (?&value) (?&ws) \z
"""
# Check the bytes without calling Godot's UTF-8 decoder on malformed sequences,
# which would log an engine error for an invalid reply.
const UTF8_BYTES: String = r"""(?x)
	\A (?:
		[\x01-\x7f]++ | [\xc2-\xdf][\x80-\xbf] |
		\xe0[\xa0-\xbf][\x80-\xbf] | [\xe1-\xec\xee-\xef][\x80-\xbf]{2} | \xed[\x80-\x9f][\x80-\xbf] |
		\xf0[\x90-\xbf][\x80-\xbf]{2} | [\xf1-\xf3][\x80-\xbf]{3} | \xf4[\x80-\x8f][\x80-\xbf]{2}
	)*+ \z
"""

static var _utf8: RegEx = RegEx.create_from_string(UTF8_BYTES)
static var _json: RegEx = RegEx.create_from_string(JSON_GRAMMAR.replace("STRING", JSON_STRING)
	.replace("INTEGER", JSON_INTEGER).replace("SUFFIX", JSON_NUMBER_SUFFIX))
static var _non_integer: RegEx = RegEx.create_from_string(
	JSON_STRING + r"(*SKIP)(*F)|" + JSON_INTEGER + JSON_NUMBER_SUFFIX)
static var _long_integer: RegEx = RegEx.create_from_string(
	JSON_STRING + r"(*SKIP)(*F)|" + JSON_INTEGER + JSON_NUMBER_SUFFIX + r"(*SKIP)(*F)|[0-9]{33}")
static var _nul_escape: RegEx = RegEx.create_from_string(r"\\\\(*SKIP)(*F)|\\u0000")
static var _invalid_escape: RegEx = RegEx.create_from_string(r"\\\\(*SKIP)(*F)|\\v|[\x00-\x1f]")


static func parse(bytes: PackedByteArray, mark_non_integer_numbers: bool = false) -> Variant:
	if not _nesting_within_limit(bytes):
		return null
	# get_string_from_ascii exposes the raw Latin-1 byte values up to the first NUL.
	var raw: String = bytes.get_string_from_ascii()
	if raw.length() != bytes.size() or _utf8.search(raw) == null:
		return null
	var message: String = bytes.get_string_from_utf8()
	if _json.search(message) == null:
		return null
	# Godot logs when decoding escaped NULs or converting oversized integers.
	if _nul_escape.search(message) != null or _long_integer.search(message) != null:
		return null
	if mark_non_integer_numbers:
		# Godot parses all numbers as floats. Mark decimals and exponents
		# with a type no discovery field accepts, leaving quoted text intact.
		message = _non_integer.sub(message, "false", true)
	var json: JSON = JSON.new()
	if json.parse(message) != OK:
		return null
	return json.data


static func stringify(value: Variant) -> String:
	# Godot 4.5.1 writes vertical tabs as \v and leaves some controls raw.
	# Escape them without changing literal backslashes or the saved names.
	var message: String = JSON.stringify(value)
	var parts: PackedStringArray = []
	var offset: int = 0
	for invalid: RegExMatch in _invalid_escape.search_all(message):
		parts.append(message.substr(offset, invalid.get_start() - offset))
		var token: String = invalid.get_string()
		var codepoint: int = 11 if token == r"\v" else token.unicode_at(0)
		parts.append("\\u%04x" % codepoint)
		offset = invalid.get_end()
	parts.append(message.substr(offset))
	return "".join(parts)


static func encode(value: Variant, depth: int = 0) -> String:
	# Godot's regular JSON writer rounds very small numbers to zero. Preserve
	# the full numeric value and reject non-JSON values instead of coercing them.
	if depth > MAX_DEPTH:
		return ""
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return stringify(value)
		TYPE_FLOAT:
			return String.num_scientific(value) if is_finite(value) else ""
		TYPE_ARRAY:
			var elements: PackedStringArray = []
			for element: Variant in value:
				var encoded: String = encode(element, depth + 1)
				if encoded.is_empty():
					return ""
				elements.append(encoded)
			return "[" + ",".join(elements) + "]"
		TYPE_DICTIONARY:
			var fields: PackedStringArray = []
			for key: Variant in value:
				if not key is String:
					return ""
				var encoded: String = encode(value[key], depth + 1)
				if encoded.is_empty():
					return ""
				fields.append(stringify(key) + ":" + encoded)
			return "{" + ",".join(fields) + "}"
	return ""


static func _nesting_within_limit(bytes: PackedByteArray) -> bool:
	# Bound recursion before the grammar regex sees the document.
	var depth: int = 0
	var in_string: bool = false
	var escaped: bool = false
	for byte: int in bytes:
		if in_string:
			if escaped:
				escaped = false
			elif byte == 0x5c: # Backslash
				escaped = true
			elif byte == 0x22: # Quote
				in_string = false
			continue
		match byte:
			0x22:
				in_string = true
			0x5b, 0x7b: # Opening bracket or brace
				depth += 1
				if depth > MAX_DEPTH:
					return false
			0x5d, 0x7d: # Closing bracket or brace
				depth -= 1
				if depth < 0:
					return false
	return depth == 0 and not in_string
