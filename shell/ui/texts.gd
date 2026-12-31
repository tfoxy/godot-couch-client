extends RefCounted
## Device language and the shell's own words. Host-supplied strings bypass this lookup.

const Catalogue = preload("res://shell/ui/text_catalogues.gd")
const LANGUAGES := ["en", "zh-Hans", "de", "es-419", "es-ES", "fr", "it", "ja", "ko",
	"pl", "pt-BR", "ru", "th", "tr"]
const LATIN_AMERICA := ["419", "us", "ar", "bo", "cl", "co", "cr", "cu", "do", "ec", "gt",
	"hn", "mx", "ni", "pa", "pe", "pr", "py", "sv", "uy", "ve"]

const DECIMAL_COMMA := ["de", "es-ES", "fr", "it", "pl", "pt-BR", "ru", "tr"]

static var _choices := language_choices(OS.get_environment("COUCHCLIENT_LANG"), _preferences(), OS.get_locale())
static var language: String = _choices[0] if not _choices.is_empty() else "en"
static var _catalogues := Catalogue.MESSAGES
static var _placeholder := RegEx.create_from_string("\\{([a-zA-Z_][a-zA-Z0-9_]*)\\}")
static var _sentence_end := RegEx.create_from_string("[.!?…。！？]$")


## System fonts draw some characters by language, such as the Japanese full stop. The engine would
## take the device's first language, which can be one the shell has no words for.
static func _static_init() -> void:
	TranslationServer.set_locale(language)


static func _preferences() -> PackedStringArray:
	var preferred := OS.get_preferred_locales()
	# Godot exposes the platform's list where it has one. On Unix, LANGUAGE
	# is the ordered preference list used by desktop applications.
	if OS.get_name() == "Linux" or OS.get_name() == "FreeBSD":
		var languages := OS.get_environment("LANGUAGE")
		if not languages.is_empty():
			preferred = languages.split(":", false) + preferred
	# On Android Godot gives the first language only.
	elif OS.get_name() == "Android":
		preferred = locale_list(_android_language_tags()) + preferred
	return preferred


## Android's list of the player's languages as comma separated tags, or "" where it cannot be read.
static func _android_language_tags() -> String:
	if not Engine.has_singleton("JavaClassWrapper"):
		return ""
	var java := Engine.get_singleton("JavaClassWrapper")
	var list_class: Variant = java.call("wrap", "android.os.LocaleList")
	if list_class == null or not list_class.has_java_method("getDefault"):
		return ""
	var list: Variant = list_class.getDefault()
	if list == null or not list.has_java_method("toLanguageTags"):
		return ""
	return str(list.toLanguageTags())


static func locale_list(tags: String) -> PackedStringArray:
	return tags.split(",", false)


## Takes a tag however a platform writes it: "zh-Hans-CN", "zh_CN_#Hans", "es_US_#u-mu-celsius",
## "de_DE.UTF-8@euro". Variants and extensions are ignored.
static func supported_language(value: String) -> String:
	var tag := value.strip_edges().to_lower().get_slice(".", 0).get_slice("@", 0)
	var parts := tag.replace("_", "-").split("-")
	var script := ""
	var region := ""
	for raw: String in parts.slice(1):
		var part := raw.trim_prefix("#")
		if part.length() == 1:
			break
		if script.is_empty() and part.length() == 4 and _letters(part):
			script = part
		elif region.is_empty() and ((part.length() == 2 and _letters(part))
				or (part.length() == 3 and part.is_valid_int())):
			region = part
	match parts[0]:
		"zh":
			# Only Simplified Chinese is offered: a written script decides, else the region.
			return "zh-Hans" if script == "hans" or (script.is_empty() and region in ["", "cn", "sg"]) else ""
		"pt":
			return "pt-BR" if region in ["", "br"] else ""
		"es":
			if region in ["", "es"]:
				return "es-ES"
			return "es-419" if region in LATIN_AMERICA else ""
	return parts[0] if parts[0] in LANGUAGES else ""


static func _letters(part: String) -> bool:
	for character: String in part:
		if character < "a" or character > "z":
			return false
	return true


static func language_choices(override: String, preferred: PackedStringArray, fallback := "") -> PackedStringArray:
	if override in LANGUAGES:
		return PackedStringArray([override])
	var choices := PackedStringArray()
	for candidate: String in preferred + PackedStringArray([fallback]):
		var supported := supported_language(candidate)
		if not supported.is_empty() and supported not in choices:
			choices.append(supported)
	return choices


static func host_language(offered: Array, choices := _choices) -> String:
	for choice: String in choices:
		if choice in offered:
			return choice
		for tag: String in offered:
			if supported_language(tag) == choice:
				return tag
	return ""


static func t(key: String, args := {}, in_english := false) -> String:
	if key.is_empty():
		return ""
	var english: Dictionary = Catalogue.MESSAGES.en
	assert(english.has(key) or _catalogues.get(language, {}).has(key), "Unknown text key: " + key)
	var messages: Dictionary = english if in_english else _catalogues.get(language, english)
	var value: String = messages.get(key, english.get(key, ""))
	# Replace only placeholders in the template. Values can contain braces too.
	var result := ""
	var start := 0
	for match_: RegExMatch in _placeholder.search_all(value):
		result += value.substr(start, match_.get_start() - start)
		var name := match_.get_string(1)
		assert(args.has(name), "Missing text argument: " + name)
		result += str(args.get(name, ""))
		start = match_.get_end()
	return result + value.substr(start)


## An already rounded number as the language writes it, as Intl does in the web client. The engine's
## own formatting leaves these languages' numbers unchanged.
static func number(value: Variant) -> String:
	var text := str(value)
	return text.replace(".", ",") if language in DECIMAL_COMMA else text


## A part of a line as a sentence: ended as the language ends one, unless it already ends.
## The web client's `sentence` is the same rule.
static func sentence(part: String) -> String:
	var text := part.strip_edges()
	return text if text.is_empty() or _sentence_end.search(text) != null else t("text.sentence", {"text": text})


## Sentences one after another, parted as the language parts them.
static func sentences(parts: PackedStringArray) -> String:
	var joined := ""
	for part: String in parts:
		if not part.is_empty():
			joined = part if joined.is_empty() else t("text.sentences", {"first": joined, "second": part})
	return joined


## Cardinal forms for the integer counts shown by the shell.
static func plural(key: String, count: int) -> String:
	var n := absi(count)
	var form := "other"
	match language:
		"zh-Hans", "ja", "ko", "th":
			pass
		"ru", "pl":
			if n == 1 or (language == "ru" and n % 10 == 1 and n % 100 != 11):
				form = "one"
			elif n % 10 in [2, 3, 4] and n % 100 not in [12, 13, 14]:
				form = "few"
			else:
				form = "many"
		"fr", "pt-BR":
			if n <= 1:
				form = "one"
			elif n % 1000000 == 0:
				form = "many"
		"es-ES", "es-419", "it":
			if n == 1:
				form = "one"
			elif n != 0 and n % 1000000 == 0:
				form = "many"
		_:
			if n == 1:
				form = "one"
	var messages: Dictionary = _catalogues.get(language, Catalogue.MESSAGES.en)
	if not messages.has(key + "." + form):
		form = "one" if n == 1 else "other"
	return t(key + "." + form, {"count": number(count)})


## Scene text is marked with the catalogue key. Resolve it before children enter
## the tree, including overrides on instanced scenes. Disable automatic translation
## on UI roots so names and host text are never looked up as translation keys.
static func localize_scene(root: Node) -> void:
	if root is Control or root is CanvasLayer:
		root.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	_localize_nodes(root)


static func _localize_nodes(node: Node) -> void:
	for name: StringName in node.get_meta_list():
		var property := str(name)
		if property.ends_with("_key") and property.trim_suffix("_key") in [
				"text", "title", "tooltip_text", "placeholder_text", "accessibility_name",
				"accessibility_description", "ok_text", "cancel_text", "message"]:
			node.set(property.trim_suffix("_key"), t(node.get_meta(name)))
			node.remove_meta(name)
	for child: Node in node.get_children():
		_localize_nodes(child)
