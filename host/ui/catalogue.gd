extends RefCounted
## Locale selection and cardinal number forms are independent of the game's locale.

const TAGS := ["en", "zh-Hans", "de", "es-419", "es-ES", "fr", "it", "ja", "ko", "pl", "pt-BR", "ru", "th", "tr"]
const LATIN_AMERICA := ["ar", "bo", "cl", "co", "cr", "cu", "do", "ec", "gt", "hn", "mx", "ni", "pa", "pe", "pr", "py", "sv", "uy", "ve", "us", "419"]

var tag := "en"
var _messages: Dictionary = {}


static func select_language(requested: String) -> String:
	var normalized := requested.strip_edges().replace("_", "-").to_lower()
	for supported in TAGS:
		if normalized == supported.to_lower():
			return supported
	var language := normalized.get_slice("-", 0)
	if language in TAGS:
		return language
	# A bare Chinese tag and the Simplified regions use the Simplified catalogue.
	if normalized in ["zh", "zh-cn", "zh-sg"] or normalized.begins_with("zh-hans-"):
		return "zh-Hans"
	if language == "es":
		return "es-419" if normalized.get_slice("-", 1) in LATIN_AMERICA else "es-ES"
	if language == "pt":
		return "pt-BR"
	return "en"


func load_language(requested: String) -> void:
	var selected := select_language(requested)
	if selected == tag and not _messages.is_empty():
		return
	tag = selected
	var directory: String = get_script().resource_path.get_base_dir().path_join("texts")
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(directory.path_join(tag + ".json")))
	_messages = parsed if parsed is Dictionary else {}


static func cardinal(language: String, count: int) -> String:
	match language:
		"zh-Hans", "ja", "ko", "th":
			return "other"
		"pl":
			if count == 1:
				return "one"
			if count % 10 in [2, 3, 4] and count % 100 not in [12, 13, 14]:
				return "few"
			return "many"
		"ru":
			if count % 10 == 1 and count % 100 != 11:
				return "one"
			if count % 10 in [2, 3, 4] and count % 100 not in [12, 13, 14]:
				return "few"
			return "many"
		"fr", "pt-BR", "es-419", "es-ES", "it":
			if count == 1 or (count == 0 and language in ["fr", "pt-BR"]):
				return "one"
			if count != 0 and count % 1000000 == 0:
				return "many"
			return "other"
	return "one" if count == 1 else "other"


func text(key: String, args: Dictionary = {}, count: int = -1) -> String:
	if count >= 0:
		key += "." + cardinal(tag, count)
	if not _messages.has(key):
		push_error("Host dialog: missing text " + tag + ":" + key)
		return key
	var template: String = _messages[key]
	if args.is_empty():
		return template
	# Walk the template once. Caller-owned strings can themselves contain braces.
	var result := ""
	var start := 0
	var opening := template.find("{", start)
	while opening >= 0:
		var closing := template.find("}", opening + 1)
		if closing < 0:
			break
		result += template.substr(start, opening - start)
		var argument := template.substr(opening + 1, closing - opening - 1)
		result += str(args.get(argument, template.substr(opening, closing - opening + 1)))
		start = closing + 1
		opening = template.find("{", start)
	return result + template.substr(start)
