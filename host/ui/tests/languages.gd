extends RefCounted
## Exercise the actual catalogue consumers and measure their controls in every locale.

const Dialog := preload("res://couch_host_ui/dialog.gd")
const Catalogue := preload("res://couch_host_ui/catalogue.gd")
const ADDRESS := "http://192.168.100.189:14452/"
const LONG_ADDRESS := "http://long-host-name-for-local-network-access-with-many-parts.example.local:14452/"
const REPORT := "Caller report {name}\n192.168.1.22"

class TracedDialog extends Dialog:
	var used: Dictionary = {}
	var spoken: Dictionary = {}

	func text(key: String, args: Dictionary = {}, count: int = -1) -> String:
		used[key] = true
		var result := super(key, args, count)
		spoken[result] = true
		return result


var runner: SceneTree
var _seen: Dictionary = {}
var _errors: Array[String] = []
var _allowed: Dictionary = {}
var _translated: Dictionary = {}
var _visible_words: Array[Control] = []


func _init(test_runner: SceneTree) -> void:
	runner = test_runner


func run(parent: Control) -> void:
	var started := Time.get_ticks_msec()
	_check_forms()
	await _live_change(parent)
	for dimensions in [Vector2i(1920, 1080), Vector2i(1680, 1260)]:
		runner.root.size = dimensions
		parent.size = Vector2(dimensions)
		for tag in Catalogue.TAGS:
			await _language(parent, tag, dimensions)
	var english: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://couch_host_ui/texts/en.json"))
	var roots: Dictionary = {}
	for key in english:
		var root: String = key.trim_suffix(".one").trim_suffix(".other")
		roots[root] = true
	for key in roots:
		if not _seen.has(key):
			print("Unused catalogue key: ", key)
			runner.check("catalogue-used-" + key, false)
	runner.check("all-catalogue-roots-used", roots.size() == _seen.size())
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
	print("LANGUAGES suite wall ms: ", Time.get_ticks_msec() - started)


func _check_forms() -> void:
	var aliases := {
		"EN_us": "en", "de-AT": "de", "fr-CA": "fr", "es": "es-ES",
		"ES_mx": "es-419", "es-419": "es-419", "pt": "pt-BR", "pt-BR": "pt-BR",
		"zh": "zh-Hans", "zh-CN": "zh-Hans", "zh-SG": "zh-Hans", "zh-Hans-CN": "zh-Hans",
		"zh-Hant": "en", "zh-Hant-CN": "en", "zh-TW": "en", "zh-HK": "en", "zh-MO": "en",
		"xx-YY": "en", "../de": "en", "": "en",
	}
	for tag in aliases:
		runner.check("locale-" + tag, Catalogue.select_language(tag) == aliases[tag])
	var counts := [0, 1, 2, 3, 4, 5, 11, 12, 14, 21, 22, 25, 101, 112, 1000000]
	var expected := {
		"pl": "many one few few few many many many many many few many many many many",
		"ru": "many one few few few many many many many one few many one many many",
		"fr": "one one other other other other other other other other other other other other many",
		"pt-BR": "one one other other other other other other other other other other other other many",
		"es-ES": "other one other other other other other other other other other other other other many",
		"it": "other one other other other other other other other other other other other other many",
		"en": "other one other other other other other other other other other other other other other",
		"ja": "other other other other other other other other other other other other other other other",
	}
	for tag in Catalogue.TAGS:
		var key: String = {"de": "en", "tr": "en", "es-419": "es-ES", "zh-Hans": "ja",
			"ko": "ja", "th": "ja"}.get(tag, tag)
		var forms: PackedStringArray = expected[key].split(" ")
		var catalogue := Catalogue.new()
		catalogue.load_language(tag)
		var messages: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://couch_host_ui/texts/" + tag + ".json"))
		var ok := true
		for i in counts.size():
			var count: int = counts[i]
			ok = ok and Catalogue.cardinal(tag, count) == forms[i]
			for root in ["players.earlier", "players.dropped", "players.seconds", "textures.left", "textures.failures"]:
				var wanted: String = messages[root + "." + forms[i]]
				ok = ok and catalogue.text(root, {"count": count}, count) == wanted.replace("{count}", str(count))
			var wanted: String = messages["players.problems." + forms[i]]
			ok = ok and catalogue.text("players.problems", {"count": 98, "problems": count}, count) == wanted.replace("{count}", "98").replace("{problems}", str(count))
		runner.check("plural-rules-" + tag, ok)
	var catalogue := Catalogue.new()
	catalogue.load_language("de")
	runner.check("german-players-caption", catalogue.text("players") == "Spieler")
	runner.check("caller-placeholders-verbatim",
		catalogue.text("players.stage", {"line": "{progress}", "progress": "step 3"}) == "{progress}, step 3")


func _frames() -> void:
	for frame in 4:
		await runner.process_frame


func _apply(dialog: Dialog, fixture: String) -> void:
	var data: Dictionary = runner.example(fixture)
	dialog.update(data.section, data.value)


func _live_change(parent: Control) -> void:
	var dialog: Dialog = runner._new_dialog(parent, {"report": func(_id: String) -> String: return REPORT})
	_apply(dialog, "players-problem")
	dialog.open()
	await _frames()
	var details: Control
	# Find the real action by its caption, without depending on container order.
	for action in dialog._players._detail.find_child("Actions", true, false).get_children():
		if action.get_meta("button_caption", "") == "Details":
			details = action
	details.grab_focus()
	var sections: Dictionary = dialog.sections.values.duplicate(true)
	dialog.setup({"language": "de"})
	await _frames()
	runner.check("language-change-focus", details.has_focus() and details.get_meta("button_caption") == dialog.text("players.details")
		and dialog._players._open_key == "problem:blocked" and dialog.sections.values == sections)
	dialog._players._show_report("blocked")
	dialog._players.copy_feedback(true)
	dialog._players._report_copy.grab_focus()
	dialog.setup({"language": "ja"})
	await _frames()
	runner.check("language-change-report", dialog._report_open() and dialog._players._report_copy.has_focus()
		and dialog._players._report_text.text == REPORT and dialog._players._report_feedback.text == dialog.text("copied.ok")
		and dialog.heading.text == dialog.text("players.report"))
	dialog._players.hide_report()
	dialog._show_help()
	dialog.setup({"language": "ru"})
	await _frames()
	runner.check("language-change-help", dialog._help_open and dialog.heading.text == dialog.text("help")
		and dialog._back.has_focus())
	dialog._hide_help()
	dialog._open_list("networks")
	await _frames()
	var owner := dialog.get_viewport().gui_get_focus_owner()
	dialog.setup({"language": "pl"})
	await _frames()
	var recommended: bool = false
	for row in dialog._list_entries:
		var entry: Dictionary = row.get_meta("entry")
		if entry.get("recommended", false):
			recommended = row.get_node("Line").text == dialog.text("network.recommended", {"line": entry.line})
	runner.check("language-change-list", dialog._list_section == "networks" and owner.has_focus() and recommended)
	runner.check("language-change-fixed", dialog._help.get_meta("button_caption") == dialog.text("help")
		and dialog._copy.get_meta("button_caption") == dialog.text("copy")
		and dialog._back.get_meta("button_caption") == dialog.text("back")
		and dialog.close_button.get_meta("button_caption") == dialog.text("close"))
	dialog._close_list()
	_apply(dialog, "notices-info")
	await _frames()
	# Fixture includes a notice action, whose identity and focus survive a language repaint.
	var action: Control = dialog._notice_stack.find_child("Action", true, false)
	if action != null:
		action.grab_focus()
	dialog.setup({"language": "fr"})
	await _frames()
	runner.check("language-change-notice-focus", action != null and action.has_focus())
	_apply(dialog, "players-empty")
	await _frames()
	runner.check("language-change-hidden-intro", dialog._players._intro.find_child("Title", true, false).text == dialog.text("players.step1.title"))
	dialog.close()
	await runner.process_frame


func _language(parent: Control, tag: String, dimensions: Vector2i) -> void:
	var old_locale := TranslationServer.get_locale()
	TranslationServer.set_locale("ar")
	var dialog := TracedDialog.new()
	dialog.hide()
	dialog.setup({"language": tag, "internet": true,
		"report": func(_id: String) -> String: return REPORT,
		"help": [{"title": "Caller help", "text": "Caller help text {name}"}]})
	parent.add_child(dialog)
	runner._fill(dialog)
	dialog.open()
	dialog.set_pointer(true)
	var prefix := tag + "-" + str(dimensions)
	var code: Dictionary = runner.example("code-ready").value
	code.address = ADDRESS
	code.copy = ADDRESS
	dialog.update("code", code)
	await _measure(dialog, prefix + "-empty")
	_check_address(dialog, prefix, ADDRESS)
	var preparing: Dictionary = runner.example("textures-running").value
	preparing.done = 0
	preparing.total = 0
	preparing.left = 0
	dialog.update("textures", preparing)
	await _measure(dialog, prefix + "-textures-preparing")
	runner.check("language-rail-preparing-" + prefix, dialog._rail_entries.textures.get_node("Value").text
		== dialog.text("textures.preparing"))
	_apply(dialog, "textures-none")
	code.address = LONG_ADDRESS
	code.copy = LONG_ADDRESS
	dialog.update("code", code)
	await _measure(dialog, prefix + "-long-address")
	_check_address(dialog, prefix + "-long", LONG_ADDRESS)
	code.address = ADDRESS
	code.copy = ADDRESS
	dialog.update("code", code)
	dialog._show_help()
	await _measure(dialog, prefix + "-help")
	dialog._hide_help()
	# Use all network kinds, including the local-name tip without a supplied warning.
	var networks: Dictionary = runner.example("networks-list").value
	networks.entries[5].warning = ""
	dialog.update("networks", networks)
	dialog._open_list("networks")
	await _measure(dialog, prefix + "-networks")
	dialog._close_list()
	dialog._open_list("ways")
	await _measure(dialog, prefix + "-ways")
	dialog._close_list()
	_apply(dialog, "players-problem")
	await _measure(dialog, prefix + "-problem")
	var phone_hint: Dictionary = runner.example("textures-none").value
	phone_hint.phones = [{"name": "Leo", "kind": "phone"}]
	dialog.update("textures", phone_hint)
	await _measure(dialog, prefix + "-phone-hint")
	_apply(dialog, "textures-none")
	dialog._players._show_report("blocked")
	dialog._players.copy_feedback(false)
	await _measure(dialog, prefix + "-report")
	dialog._players.copy_feedback(true)
	await _measure(dialog, prefix + "-report-copied")
	dialog._players.hide_report()
	dialog._players._toggle_row("person:leo")
	await _measure(dialog, prefix + "-device")
	_apply(dialog, "players-solved")
	dialog._players._toggle_earlier()
	await _measure(dialog, prefix + "-solved")
	dialog._choose_page("textures")
	for state in ["none", "running", "cancelling", "ready", "partial", "failed"]:
		var textures: Dictionary = runner.example("textures-" + state).value
		textures.phones = [{"name": "Leo", "kind": "phone"}, {"name": "Marta", "kind": "tablet"},
			{"name": "PC user", "kind": "pc"}, {"name": "Unknown user", "kind": "unknown"}]
		dialog.update("textures", textures)
		await _measure(dialog, prefix + "-textures-" + state)
		if state in ["partial", "failed"]:
			var explanation: Label = dialog._textures._explanation
			var full_width := TextLine.new()
			full_width.add_string(explanation.text, explanation.get_theme_font("font"),
				explanation.get_theme_font_size("font_size"), explanation.language)
			var minimum := minf(220 * dialog.unit, full_width.get_line_width())
			var scroll: ScrollContainer = dialog._notice_scroll
			var bar := scroll.get_v_scroll_bar()
			var gap: float = (scroll.get_global_rect().end.x - ceili(bar.get_combined_minimum_size().x)
				- dialog._textures.get_global_rect().end.x) / dialog.unit
			runner.check("texture-retry-text-width-" + prefix + "-" + state, explanation.size.x >= minimum - 0.1)
			runner.check("texture-retry-scrollbar-gap-" + prefix + "-" + state, gap >= 11.9)
	var outdated: Dictionary = runner.example("textures-partial").value
	outdated.failed = 0
	outdated.left = 3
	dialog.update("textures", outdated)
	await _measure(dialog, prefix + "-textures-new")
	dialog._choose_page("mods")
	dialog.update("mods", runner._five_mods())
	await _measure(dialog, prefix + "-mods")
	if dimensions == Vector2i(1920, 1080) and tag in ["en", "de"]:
		# Scrollbar visibility follows its child's deferred minimum-size update.
		await runner.process_frame
		await runner.process_frame
		var bar: VScrollBar = dialog._notice_scroll.get_v_scroll_bar()
		if bar.visible:
			print("Five mods ", tag, ": content ", dialog._mods.size, ", viewport ", dialog._notice_scroll.size, ", range ", bar.max_value)
		runner.check("five-mods-fit-" + tag, not bar.visible and dialog._mods.size.y <= dialog._notice_scroll.size.y)
	var mods: Dictionary = runner.example("mods-ask").value
	mods.entries[0].line = ""
	mods.entries[1].on = false
	mods.entries[1].locked = true
	mods.entries[1].line = ""
	dialog.update("mods", mods)
	await _measure(dialog, prefix + "-mods-ask")
	mods.erase("ask")
	dialog.update("mods", mods)
	await _measure(dialog, prefix + "-mods-status")
	dialog.update("couch_play", runner.example("couch_play-off").value)
	dialog.update("code", runner.example("code-off").value)
	dialog._choose_page("couch_play")
	await _measure(dialog, prefix + "-couch-play")
	dialog._choose_page("players")
	dialog.setup({"solo": true})
	_apply(dialog, "players-empty")
	_apply(dialog, "textures-none")
	await _measure(dialog, prefix + "-solo")
	_apply(dialog, "networks-empty")
	_apply(dialog, "ways-empty")
	dialog.update("code", {})
	await _measure(dialog, prefix + "-no-network")
	_seen.merge(dialog.used, true)
	dialog.close()
	await runner.process_frame
	TranslationServer.set_locale(old_locale)


func _check_address(dialog: Dialog, prefix: String, expected: String) -> void:
	var label: Label = dialog._address
	var shaped := TextLine.new()
	shaped.add_string(expected, label.get_theme_font("font"), label.get_theme_font_size("font_size"), label.language)
	var available: float = dialog.address_panel.size.x - 40 * dialog.unit
	var fits := shaped.get_line_width() <= available
	var intact := label.text == expected and label.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING \
		and label.get_line_count() == label.get_visible_line_count() \
		and dialog.address_panel.get_global_rect().encloses(label.get_global_rect()) \
		and dialog.get_global_rect().encloses(dialog.address_panel.get_global_rect())
	if fits:
		intact = intact and label.get_line_count() == 1 and label.size.x + 1 >= shaped.get_line_width()
	else:
		intact = intact and label.get_line_count() > 1
	var base: Dictionary = Dialog.measures(dialog.size)
	var code_top: float = dialog.code_panel.position.y / dialog.unit
	var address_height: float = dialog.address_panel.size.y / dialog.unit
	var full_height: float = base.panel.size.y
	var expected_code_height: float = minf(base.left.size.x, full_height - code_top - 10 - address_height)
	var height_correct := absf(dialog.code_panel.size.y / dialog.unit - expected_code_height) <= 0.01
	runner.check("address-intact-" + prefix, intact and height_correct)


func _add_strings(value: Variant) -> void:
	if value is String:
		_allowed[value] = true
	elif value is Array:
		for item in value:
			_add_strings(item)
	elif value is Dictionary:
		for item in value.values():
			_add_strings(item)


func _known(caption: String) -> bool:
	if _allowed.has(caption) or caption.is_valid_int():
		return true
	# Two numeric rail counts and the two pieces of the Mods introduction.
	var pieces := caption.split("/")
	if pieces.size() == 2 and pieces[0].is_valid_int() and pieces[1].is_valid_int():
		return true
	for piece in _allowed:
		if caption.begins_with(piece + " ") and _allowed.has(caption.substr(piece.length() + 1)):
			return true
	var lines := caption.split("\n")
	if lines.size() > 1:
		for line in lines:
			if not _allowed.has(line):
				return false
		return true
	return false


func _measure(dialog: TracedDialog, name: String) -> void:
	# Nested layouts settle before the third frame.
	for frame in 3:
		await runner.process_frame
	_errors.clear()
	_visible_words.clear()
	_translated = dialog.spoken
	_allowed = dialog.spoken.duplicate()
	_add_strings(dialog.sections.values)
	_add_strings(dialog.options.get("help", []))
	_allowed[REPORT] = true
	_walk(dialog)
	for i in _visible_words.size():
		var a := _visible_words[i]
		for j in range(i + 1, _visible_words.size()):
			var b := _visible_words[j]
			if a.is_ancestor_of(b) or b.is_ancestor_of(a):
				continue
			var intersection := a.get_global_rect().intersection(b.get_global_rect())
			if intersection.size.x > 2 and intersection.size.y > 2:
				_errors.append("overlap: %s and %s" % [a.get_path(), b.get_path()])
	for entry in dialog._rail_entries.values():
		if entry.is_visible_in_tree():
			var icon: Rect2 = entry.get_node("Icon").get_global_rect()
			if icon.intersects(entry.get_node("Title").get_global_rect()) or icon.intersects(entry.get_node("Value").get_global_rect()):
				_errors.append("rail text overlaps icon: " + str(entry.get_path()))
	# The tip overlays other controls by design. Inspect its own text and bounds separately.
	if is_instance_valid(dialog._tip):
		_walk(dialog._tip)
	if "accessibility_name" in dialog.close_button:
		for control in dialog._focus_order():
			if str(control.get("accessibility_name")).is_empty():
				_errors.append("unnamed: " + str(control.get_path()))
	for error in _errors:
		print(name, ": ", error)
	runner.check("language-layout-" + name, _errors.is_empty())


func _walk(node: Control) -> void:
	if not node.is_visible_in_tree():
		return
	# Tips may also be supplied by the host. Check their source captions even
	# when the corresponding control does not currently have the focus.
	var tips: Dictionary = node.get_meta("tip", {})
	for value in [node.tooltip_text, tips.get("title", ""), tips.get("text", "")]:
		if not value.is_empty() and not _known(value):
			_errors.append("tip outside catalogue or caller data: " + value)
	var caption := ""
	if node is Label or node is Button or node is TextEdit:
		caption = node.text
	if not caption.is_empty():
		if not _known(caption):
			_errors.append("text outside catalogue or caller data: " + caption)
		var parent := node.get_parent() as Control
		if parent != null and not parent is ScrollContainer and not parent.get_global_rect().grow(2).encloses(node.get_global_rect()):
			_errors.append("outside parent: " + str(node.get_path()))
		var ancestor := node.get_parent()
		while ancestor is Control:
			if ancestor is ScrollContainer:
				var bounds: Rect2 = ancestor.get_global_rect().grow(2)
				var rect := node.get_global_rect()
				if rect.position.x < bounds.position.x or rect.end.x > bounds.end.x:
					_errors.append("outside scroll width: " + str(node.get_path()))
			ancestor = ancestor.get_parent()
		if node is Label or node is Button:
			var font: Font = node.get_theme_font("font")
			var points: int = node.get_theme_font_size("font_size")
			var shaped := TextLine.new()
			shaped.add_string(caption, font, points, node.language)
			var width := shaped.get_line_width()
			# Supplied captions in the fixed header/rail may be intentionally ellipsized.
			var catalogue_text: bool = _translated.has(caption) and not caption.is_valid_int()
			if node is Label:
				var label := node as Label
				if label.autowrap_mode == TextServer.AUTOWRAP_OFF and catalogue_text and width > node.size.x + 2:
					_errors.append("width: %s %.1f > %.1f (%s)" % [node.get_path(), width, node.size.x, caption])
				if label.get_minimum_size().y > label.size.y + 2 or (label.autowrap_mode != TextServer.AUTOWRAP_OFF and label.get_visible_line_count() < label.get_line_count()):
					_errors.append("height: %s %.1f > %.1f (%s)" % [node.get_path(), label.get_minimum_size().y, label.size.y, caption])
			elif width > node.size.x + 2:
				_errors.append("button width: %s %.1f > %.1f (%s)" % [node.get_path(), width, node.size.x, caption])
			if not str(node.get_path()).contains("/List/"):
				_visible_words.append(node)
	for child in node.get_children():
		if child is Control and child.name != "Tip":
			_walk(child)
