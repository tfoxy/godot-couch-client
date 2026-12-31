extends SceneTree

const Texts = preload("res://shell/ui/texts.gd")
const ConnectionHelp = preload("res://shell/ui/connection_help.gd")
const HostScreen = preload("res://shell/ui/hosts_screen.tscn")
const PlayerSelection = preload("res://shell/session/player_selection.gd")
const PickerScene = preload("res://shell/session/player_selection.tscn")

var passed := 0
var failed := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, description: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL: " + description)


func check_engine_language() -> void:
	check(TranslationServer.get_locale() == TranslationServer.standardize_locale(Texts.language),
		"the engine draws characters for the language shown")


func check_host_screens() -> void:
	var original := Texts.language
	for tag: String in Texts.LANGUAGES:
		Texts.language = tag
		var ending := "。" if tag in ["ja", "zh-Hans"] else ("" if tag == "th" else ".")
		for code: String in ["reachable", "other_network"]:
			var cause := ConnectionHelp.cause({"code": code})
			var message := Texts.t("help.still_trying", {"cause": cause})
			var key := "help.the_game_has_not_replied_yet" if code == "reachable" else "help.other_network"
			check(message.ends_with(Texts.t(key) + ending), "connection punctuation in " + tag + " " + code)
		var screen := HostScreen.instantiate()
		root.add_child(screen)
		var expected: Dictionary = Texts.Catalogue.MESSAGES.get(tag, {})
		var heading: Label = screen.get_node("SafeArea/Margin/Body/Header/Heading")
		var connect_button: Button = screen.get_node("%Connect")
		var address: LineEdit = screen.get_node("%Address")
		check(heading.text == expected.get("hosts.title") and connect_button.text == expected.get("hosts.connect")
			and address.accessibility_name == expected.get("hosts.address")
			and address.placeholder_text == expected.get("hosts.host_or_host_port"), "hosts screen in " + tag)
		screen.free()
	Texts.language = original


func check_numbers() -> void:
	var original := Texts.language
	var cases: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://number-cases.json"))
	for tag: String in Texts.LANGUAGES:
		Texts.language = tag
		var written := [Texts.number("1.50"), Texts.number("-0.25")]
		check(written == cases.get(tag), "decimals in " + tag + " " + str(written))
	Texts.language = original


func _run() -> void:
	var cases: Array = JSON.parse_string(FileAccess.get_file_as_string("res://locale-cases.json"))
	for item: Dictionary in cases:
		var choices := Texts.language_choices(item.get("override", ""), PackedStringArray(item.preferred),
			item.get("fallback", ""))
		check(("en" if choices.is_empty() else choices[0]) == item.expected, str(item))
		check(Texts.host_language(item.get("offered", Texts.LANGUAGES), choices)
			== item.get("host", "" if choices.is_empty() else item.expected), "host " + str(item))
	# Android's own list: every preferred language counts, not only the first.
	for item: Array in [["pt-PT,fr-FR", "", "fr"], ["zh-Hans-CN,en-US", "", "zh-Hans"],
			["", "de_DE", "de"]]:
		var choices := Texts.language_choices("", Texts.locale_list(item[0]), item[1])
		check(not choices.is_empty() and choices[0] == item[2], "Android languages " + str(item))
	check(Texts.language == "en", "test language override")
	check(Texts.t("join.title") == "Choose a player", "English source")
	check(Texts.t("settings.change_description", {"name": "{to}", "from": "A", "to": "B"})
		== "{to}: A → B", "placeholders never replace host-supplied values")
	check(Texts.plural("join.devices", 1) == "1 device", "singular")
	check(Texts.plural("join.devices", 2) == "2 devices", "plural")
	check_numbers()
	check_engine_language()
	check_host_screens()
	var scene := HostScreen.instantiate()
	root.add_child(scene)
	var heading: Label = scene.get_node("SafeArea/Margin/Body/Header/Heading")
	check(heading.text == Texts.t("hosts.title"), "scene text resolved")
	check(not heading.can_auto_translate(), "scene text cannot be automatically translated")
	# A real engine translation must affect ordinary controls but never host text.
	var previous_locale := TranslationServer.get_locale()
	var translation := Translation.new()
	translation.locale = "de"
	translation.add_message("Choose a player", "Spieler wählen")
	translation.add_message("join.title", "Spieler auswählen")
	TranslationServer.add_translation(translation)
	TranslationServer.set_locale("de")
	var ordinary := Label.new()
	root.add_child(ordinary)
	check(ordinary.atr("Choose a player") == "Spieler wählen", "engine translation fixture is active")
	var picker: PlayerSelection = PickerScene.instantiate()
	root.add_child(picker)
	picker.rows.display(null, [{"id": "a", "name": "Choose a player", "devices": 1,
		"joinable": false, "reason": "join.title"}, {"id": "b", "name": "join.title", "devices": 1,
		"joinable": true}])
	var first := picker.rows.buttons["a"]
	var second := picker.rows.buttons["b"]
	check(first.label.text == "Choose a player" and first.label.atr(first.label.text) == "Choose a player",
		"player name matching catalogue text remains verbatim")
	check(second.label.text == "join.title" and second.label.atr(second.label.text) == "join.title",
		"player name matching catalogue key remains verbatim")
	check(first.reason.text == "join.title" and first.reason.atr(first.reason.text) == "join.title",
		"host reason matching catalogue key remains verbatim")
	var game: Control = scene._add_host(scene.get_node("%Nearby"), "https://example.test", "Choose a player", false)
	var game_name: Label
	for label: Label in game.find_children("*", "Label", true, false):
		if label.text == "Choose a player":
			game_name = label
	check(game_name != null and game_name.atr(game_name.text) == "Choose a player", "game name remains verbatim")
	TranslationServer.set_locale(previous_locale)
	TranslationServer.remove_translation(translation)
	ordinary.queue_free()
	picker.queue_free()
	scene.queue_free()
	print("Native locale: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
