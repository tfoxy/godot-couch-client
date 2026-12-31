extends "res://session_panel_test.gd"
## One process per language, including strings translated at script load. Reuse
## the panel suite's offline session and profile instead of connecting to a host.

const Texts = preload("res://shell/ui/texts.gd")
const Settings = preload("res://shell/storage/player_settings.gd")
const Entry = preload("res://shell/session/entry.gd")
const Help = preload("res://shell/ui/connection_help.gd")
const Hosts = preload("res://shell/ui/hosts_screen.gd")
const Picker = preload("res://shell/session/player_selection.gd")
const Scan = preload("res://shell/ui/scan_screen.gd")
const WebTransport = preload("res://shell/session/web_transport.gd")
const ADDRESS := "http://192.168.1.5:13337"

class OfflineDiscovery extends "res://shell/net/discovery.gd":
	func start() -> void:
		pass

class ListedHost extends Host:
	func players() -> Dictionary:
		return {"ok": true, "nameEntry": true, "players": [
			{"name": "Alex", "id": "a", "joinable": true, "devices": 2},
			{"name": "Sam", "id": "b", "joinable": false, "devices": 1, "reason": Texts.t("join.access_off")}]}


var entry: Entry
var settings := Settings.new()
var prefix: String
var pictures := OS.get_environment("LAYOUT_PICTURES")
var widest := 0.0
var boxes: Array[Control] = []
var scrolls: Array[ScrollBar] = []


func _run() -> void:
	check(Texts.language == OS.get_environment("COUCHCLIENT_LANG"), "requested locale loaded")
	for window: Vector2i in SIZES:
		if not pictures.is_empty() and window != root.size:
			continue
		await resize(window)
		prefix = "%s %dx%d " % [Texts.language, window.x, window.y]
		entry = EntryScene.instantiate()
		entry._background = true
		var hosts: Hosts = entry.get_node("HostsScreen")
		hosts._discovery.free()
		hosts._discovery = OfflineDiscovery.new()
		root.add_child(entry)
		if window == SIZES[0]:
			await glyphs(hosts.get_node("%Address"))
		await first()
		await players()
		await errors()
		entry.free()
		await pages()
		await packs()
	print("Layout ", Texts.language, ": ", checks - failures, " passed, ", failures, " failed")
	quit(1 if failures else 0)


## Shape the actual messages, including combining marks in context. A missing
## glyph can have a nonzero index (the code point for a hex box) but no font.
func glyphs(field: LineEdit) -> void:
	var server := TextServerManager.get_primary_interface()
	var font := field.get_theme_font("font")
	var messages: Dictionary = Texts.Catalogue.MESSAGES[Texts.language]
	var characters := {}
	var fonts := {}
	var sample := ""
	var total := 0
	var joiners := 0
	for key: String in messages:
		var text: String = messages[key]
		var line := TextLine.new()
		check(line.add_string(text, font, field.get_theme_font_size("font_size")), key + " shaped")
		var covered := PackedByteArray()
		covered.resize(text.length())
		for glyph: Dictionary in server.shaped_text_get_glyphs(line.get_rid()):
			# Godot deliberately assigns U+2060 WORD JOINER index and advance zero.
			if text[glyph.start] == "\u2060" and glyph.end == glyph.start + 1:
				check(glyph.advance == 0, key + " word joiner is invisible")
				covered[glyph.start] = 1
				joiners += 1
				continue
			var face: RID = glyph.font_rid
			if not face.is_valid() or glyph.index == 0:
				check(false, "%s %s missing glyph U+%04X" % [Texts.language, key, text.unicode_at(glyph.start)])
				continue
			if not fonts.has(face):
				fonts[face] = server.font_get_name(face)
			total += 1
			var new_cluster := false
			for i: int in range(glyph.start, glyph.end):
				covered[i] = 1
				if not characters.has(text[i]):
					characters[text[i]] = true
					new_cluster = true
			if new_cluster:
				sample += text.substr(glyph.start, glyph.end - glyph.start)
		check(not covered.has(0), "%s %s incomplete glyph coverage" % [Texts.language, key])
	print("Glyphs ", Texts.language, ": ", messages.size(), " messages, ", characters.size(),
			" distinct characters, ", total, " glyphs, ", joiners, " word joiners, fonts ", fonts.values())
	if pictures.is_empty() or "glyphs" not in OS.get_cmdline_user_args():
		return
	var background := ColorRect.new()
	background.color = Color("#10191e")
	background.size = root.size
	root.add_child(background)
	var sheet := Label.new()
	sheet.add_theme_font_override("font", font)
	sheet.add_theme_font_size_override("font_size", 24)
	sheet.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	sheet.size = Vector2(root.size) - Vector2(64, 64)
	sheet.position = Vector2(32, 32)
	sheet.text = sample
	background.add_child(sheet)
	await process_frame
	check(sheet.get_rect().end.y <= root.size.y and sheet.get_visible_line_count() == sheet.get_line_count(),
			"glyph sheet fits")
	await capture("glyphs")
	background.free()


func first() -> void:
	var screen := entry._hosts
	screen.get_node("%ScanCode").show()
	screen.get_node("%Connect").theme_type_variation = &""
	await inspect(screen, "first")
	screen.get_node("%Lists").show()
	screen.get_node("%Player").show()
	screen.get_node("%Saved").show()
	var saved_host := screen._add_host(screen.get_node("%Saved"), ADDRESS, "Alex", true)
	var list_mark: String = {"ja": "、", "zh-Hans": "，", "th": " "}.get(Texts.language, ", ")
	var choose: Button = saved_host.get_child(0)
	check(choose.accessibility_name == "Alex" + list_mark + ADDRESS,
			prefix + "a saved host is read as '%s'" % choose.accessibility_name)
	await inspect(screen, "hosts")
	screen._status.text = Texts.t("hosts.cannot_start_a_session_check_the_address")
	screen.offer_retry(ADDRESS, "Alex")
	await inspect(screen, "hosts-error")
	screen._status.text = Texts.t("hosts.invalid_address_or_name")
	await inspect(screen, "hosts-refused")
	check(screen._status.get_line_count() <= 2,
			prefix + "the address refusal takes %d lines" % screen._status.get_line_count())
	var scan := screen._scanner
	screen.get_node("SafeArea/Margin").hide()
	scan.show()
	scan._guide(true)
	scan._warn(Scan.NOT_FOUND_TITLE, Scan.NOT_FOUND_ADVICE, Scan.NOT_FOUND_SECONDS)
	await inspect(scan, "scan")
	scan._warn(Scan.NOT_A_LINK_TITLE, Scan.NOT_A_LINK_ADVICE, Scan.WARNING_SECONDS)
	await inspect(scan, "scan-invalid")
	scan._unwarn()
	scan._on_denied()
	scan.get_node("%OpenSettings").show()
	await inspect(scan, "camera-error")
	scan.close()
	screen.dismiss()


func players() -> void:
	var picker: Picker = entry._selection
	var host := ListedHost.new(ADDRESS)
	host.other_page = "https://example.test"
	picker.present(settings, host, true, "")
	await inspect(picker, "players")
	var word_mark: String = {"ja": "、", "zh-Hans": "，"}.get(Texts.language, " ")
	var listed: Button = picker.rows.get_child(0)
	check(listed.accessibility_name == "Alex" + word_mark + Texts.plural("join.devices", 2),
			prefix + "a player is read as '%s'" % listed.accessibility_name)
	picker.refused(settings, host, "picture-unsupported", Texts.t("join.picture_unsupported"))
	await inspect(picker, "refusal")
	picker.hide()
	host.free()


func errors() -> void:
	var connecting := entry._connecting
	entry._host = ListedHost.new(ADDRESS)
	entry.add_child(entry._host)
	entry._cause = Texts.t("help.still_trying", {"cause": Help.cause({"code": "blocked"})})
	entry._warn("")
	connecting.present("Alex")
	connecting.report(Texts.t("session.reconnecting"))
	await inspect(connecting, "connecting")
	await steps(connecting)
	connecting.hide()
	var screen := entry._help
	for code: String in Help.CODES:
		screen.present({"code": code, "origin": ADDRESS, "certain": false,
			"moved": {"origin": "http://192.168.2.17:13337"},
			"check": {"facts": {"source": "192.168.2.15", "tcp": {"result": "timeout"}}}}, "Alex", true)
		screen._open_details(true)
		await inspect(screen, "help-" + code)
	screen.dismiss()


## The list of join steps under the warnings, past the time for its long-wait line:
## with the unencrypted line alone, which is the ordinary case, and with a second warning.
func steps(connecting: Node) -> void:
	var at := [0]
	connecting.clock = func() -> int: return at[0]
	var cause: String = entry._cause
	entry._cause = ""
	entry._warn("")
	connecting.present(ADDRESS)
	connecting.connecting_steps(true)
	at[0] = 1000
	connecting.offered()
	at[0] = 12000
	connecting._render()
	await inspect(connecting, "steps-connect")
	check_steps(connecting, "steps-connect", true)
	connecting.joining_steps("Alexandria Montgomery")
	connecting.report(Texts.t("join.extra"))
	at[0] = 13000
	connecting.progress("", "starting")
	at[0] = 24000
	connecting._render()
	await inspect(connecting, "steps-join")
	check_steps(connecting, "steps-join", true)
	entry._cause = cause
	entry._warn("")
	await inspect(connecting, "steps-join-two")
	check_steps(connecting, "steps-join-two", false)
	connecting.clock = Callable()


## The running row is whole. With `fits`, a low window shows every row, the long-wait line
## and Cancel without scrolling.
func check_steps(connecting: Node, page: String, fits: bool) -> void:
	var note := connecting._slow as Label
	var cancel := connecting.get_node("%Cancel") as Button
	var scroll := connecting._scroll as ScrollContainer
	check(note.is_visible_in_tree() and note.text == Texts.t("join.slow_app"), prefix + page + " long-wait line")
	# The line may be scrolled: what counts is the room between the list's opening and Cancel.
	var opening := scroll.get_global_rect().grow(1)
	var units := cancel.get_global_transform().get_scale().y
	var gap := (cancel.get_global_rect().position.y - scroll.get_global_rect().end.y) / units
	check(gap >= cancel.get_theme_constant("space_4", "Couch") - 0.5, prefix + page + " gap over Cancel %s" % gap)
	var list := connecting._list as Control
	var off_last_row := note.position.y - list.position.y - list.size.y
	check(off_last_row >= cancel.get_theme_constant("space_4", "Couch") - 0.5,
			prefix + page + " long-wait line %s under the last row" % off_last_row)
	var running: Control = connecting._rows[connecting._followed]
	check(opening.encloses(running.get_global_rect()),
			prefix + page + " running row %s in %s" % [running.get_global_rect(), opening])
	# The times end where the list does, and stand off its scroll bar when it has one.
	var bar := scroll.get_v_scroll_bar()
	var across := cancel.get_global_transform().get_scale().x
	for row: Control in connecting._rows.values():
		var time := row.get_node("Time") as Label
		if time.text.is_empty():
			continue
		var end := time.get_global_rect().end.x
		if bar.visible:
			var apart := (bar.get_global_rect().position.x - end) / across
			check(apart >= cancel.get_theme_constant("space_2", "Couch") - 0.5,
					prefix + page + " %s time %s from the scroll bar" % [row.name, apart])
		else:
			check(absf(scroll.get_global_rect().end.x - end) <= across,
					prefix + page + " %s time ends at %s of %s" % [row.name, end, scroll.get_global_rect().end.x])
	if not fits or root.size.y >= root.size.x:
		return
	check(not scroll.get_v_scroll_bar().visible, prefix + page + " the list scrolls")
	for part: Control in list.get_children() + [note]:
		check(opening.encloses(part.get_global_rect()),
				prefix + page + " %s whole: %s in %s" % [part.name, part.get_global_rect(), opening])
	check(Rect2(Vector2.ZERO, root.size).grow(1).encloses(cancel.get_global_rect()),
			prefix + page + " Cancel on screen: %s" % cancel.get_global_rect())


func pages() -> void:
	panel = PanelScene.instantiate()
	root.add_child(panel)
	var data := long_definitions()
	for group: String in ["readability", "advanced"]:
		data.settings.append(setting(group + "_example", "bool", group))
	var attempt := access_attempt(true, data, 1)
	attempt.host = Host.new(ADDRESS)
	attempt.host.host_shaders = true
	panel.open(attempt, settings, true)
	await process_frame
	await process_frame
	var fields: Fields = panel.get_node("%ProfileFields")
	for page: String in fields.pages():
		panel.show_page(page)
		panel._focus_tab(page)
		await inspect(panel, "settings-" + page)
		category_lines(prefix + "settings-" + page)
	panel.show_page("performance")
	edit(fields, "speed", 6)
	await inspect(panel.confirmation, "change")
	panel.confirmation.dismiss()
	panel.ask_leave()
	await inspect(panel.confirmation, "leave")
	panel.confirmation.dismiss()
	attempt.shared_screen = true
	set_access(attempt, false)
	panel._frames = 120
	panel._elapsed = 0.0
	panel._process(1.0)
	await inspect(panel, "view-only")
	attempt.host.free()
	done(attempt)
	panel.free()
	await help_sentences()
	joined_texts()


## A category's name is one line wherever the rail has room for it, also where the
## language lets a line break between any two characters. A tab that never wraps
## only has to be as wide as its text.
func category_lines(at: String) -> void:
	for button: Button in panel.get_node("%Nav").get_children():
		if button.autowrap_mode == TextServer.AUTOWRAP_OFF:
			check(button.size.x >= button.get_minimum_size().x, "%s category '%s' is cut off" % [at, button.text])
			continue
		var available := button.size.x - button.get_theme_stylebox("normal").get_minimum_size().x
		if button.icon != null and button.icon_alignment != HORIZONTAL_ALIGNMENT_CENTER:
			var limit := button.get_theme_constant("icon_max_width")
			available -= (minf(limit, button.icon.get_width()) if limit > 0 else float(button.icon.get_width())) \
					+ button.get_theme_constant("h_separation")
		var paragraph := TextParagraph.new()
		paragraph.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND \
				| TextServer.BREAK_ADAPTIVE | button.autowrap_trim_flags
		paragraph.width = available
		paragraph.add_string(button.text, button.get_theme_font("font"), button.get_theme_font_size("font_size"))
		check(paragraph.get_line_count() == 1,
				"%s category '%s' takes %d lines" % [at, button.text, paragraph.get_line_count()])


## The help strip ends each sentence, and parts two, as the language writes.
func help_sentences() -> void:
	panel = PanelScene.instantiate()
	root.add_child(panel)
	var data := short_definitions()
	data.settings[0].help = "Help words"
	data.settings[0].applies = "session"
	var attempt := attempt_for(data)
	var fields := await open(attempt)
	fields.select(fields.page_rows()[1])
	await process_frame
	var end: String = {"ja": "。", "zh-Hans": "。", "th": ""}.get(Texts.language, ".")
	var gap := "" if Texts.language in ["ja", "zh-Hans"] else " "
	var parts := PackedStringArray()
	for part: String in [Texts.t("settings.all_seats"), "Help words", Texts.t("settings.next_session")]:
		parts.append(part if part.right(1) in [".", "。"] else part + end)
	check(help_line() == gap.join(parts), prefix + "help '%s', not '%s'" % [help_line(), gap.join(parts)])
	done(attempt)
	panel.free()


## Sentences and numbers that the shell puts together are parted as the language parts them.
func joined_texts() -> void:
	var transport := WebTransport.new()
	transport._origin = "http://192.168.1.5:13337"
	transport.port = 13440
	transport.opened()
	var gap := "" if Texts.language in ["ja", "zh-Hans"] else " "
	var note := WebTransport.UNVERIFIED + gap + Texts.t("session.udp_port", {"port": 13440})
	check(transport.note == note, prefix + "transport note '%s'" % transport.note)
	var report := {"code": "timeout", "origin": "http://192.168.1.5:13337", "attempt": {},
			"check": {"facts": {"discovery": [{"port": 13338}, {"port": 13340}]}}}
	var mark: String = {"ja": "、", "zh-Hans": "，", "th": " "}.get(Texts.language, ", ")
	check("\n".join(Help.evidence(report)).contains("13338" + mark + "13340"),
			prefix + "ports in the evidence: %s" % [Help.evidence(report)])
	check("\n".join(Help.evidence(report, true)).contains("13338, 13340"),
			prefix + "ports in the report: %s" % [Help.evidence(report, true)])


func packs() -> void:
	var list := preload("res://shell/ui/packs_screen.tscn").instantiate()
	list.pack_index = preload("res://shell/packs/pack_index.gd").new()
	root.add_child(list)
	list.present()
	await inspect(list, "packs")
	list.free()
	var pack := preload("res://shell/ui/pack_settings_screen.tscn").instantiate()
	root.add_child(pack)
	pack.present(JSON.parse_string(FileAccess.get_file_as_string("res://demo-pack-fields.json")))
	await inspect(pack, "pack-settings")
	pack.free()
	var prompt := preload("res://shell/ui/approve_publisher.tscn").instantiate()
	root.add_child(prompt)
	prompt.show_publisher("example", "Example", "0123456789abcdef".repeat(4), ADDRESS)
	await inspect(prompt, "approve")
	prompt.free()


func inspect(screen: Node, page: String) -> void:
	await process_frame
	await process_frame
	await process_frame
	widest = 0
	boxes.clear()
	scrolls.clear()
	visit(screen, Rect2(Vector2.ZERO, root.size), prefix + page)
	check(widest > 0, prefix + page + " shows text")
	print("WIDTH ", prefix, page, " ", widest)
	var render := not pictures.is_empty() and page in OS.get_cmdline_user_args()
	if render:
		await capture(page)
	if scrolls.is_empty():
		return
	var positions: Array[float] = []
	for bar: ScrollBar in scrolls:
		positions.append(bar.value)
		bar.value = bar.max_value
	await process_frame
	for bar: ScrollBar in scrolls:
		check(bar.page > 0 and bar.value + bar.page >= bar.max_value - 1,
				prefix + page + " cannot scroll to end of " + str(bar.get_parent().name))
	if render:
		await capture(page + "-end")
	for i: int in scrolls.size():
		scrolls[i].value = positions[i]


func capture(page: String) -> void:
	await RenderingServer.frame_post_draw
	var path := pictures.path_join(prefix.replace(" ", "-") + page + ".png")
	check(root.get_texture().get_image().save_png(path) == OK, path)


## Check a scrolling list in its own coordinates. Content outside its opening
## must be reachable on that axis. Compare the opening with adjacent controls.
func visit(node: Node, bounds: Rect2, page: String) -> void:
	if node is Control:
		var item := node as Control
		# What is drawn clear is there for a screen reader alone.
		if not item.is_visible_in_tree() or item.modulate.a == 0.0:
			return
		var box := item.get_global_transform() * Rect2(Vector2.ZERO, item.size)
		var title := page + " " + str(item.name)
		var text := ""
		if item is Label or item is Button:
			text = item.text
		elif item is LineEdit:
			text = item.text if item.text else item.placeholder_text
		elif item is RichTextLabel:
			text = item.get_parsed_text()
		if not text.is_empty():
			measure(item, text, title)
		if not text.is_empty() or item is BaseButton or item is ScrollContainer or item is Slider:
			var scale := item.get_global_transform().get_scale()
			check(bounds.grow(scale.x + 0.1).encloses(box), "%s outside %s in %s" % [title, box, bounds])
			for other: Control in boxes:
				if other.is_ancestor_of(item):
					continue
				var rect := other.get_global_transform() * Rect2(Vector2.ZERO, other.size)
				check(not rect.grow(-0.5).intersects(box), "%s overlaps %s %s %s" % [title, other.name, box, rect])
			boxes.append(item)
			if item is ScrollContainer:
				var outer := boxes
				boxes = []
				var h := (item as ScrollContainer).get_h_scroll_bar()
				var v := (item as ScrollContainer).get_v_scroll_bar()
				if item.horizontal_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED and h.max_value > h.page:
					scrolls.append(h)
					box.position.x -= h.value * scale.x
					box.size.x = h.max_value * scale.x
				if item.vertical_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED and v.max_value > v.page:
					scrolls.append(v)
					box.position.y -= v.value * scale.y
					box.size.y = v.max_value * scale.y
				for child: Node in node.get_children():
					visit(child, box, page)
				boxes = outer
				return
			if item is BaseButton:
				bounds = box
		elif item.clip_contents:
			bounds = bounds.intersection(box)
	for child: Node in node.get_children():
		visit(child, bounds, page)


func measure(item: Control, text: String, title: String) -> void:
	var font_key := "normal_font" if item is RichTextLabel else "font"
	var font := item.get_theme_font(font_key)
	var pixels := item.get_theme_font_size(font_key + "_size")
	var natural := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, pixels)
	widest = maxf(widest, natural.x)
	var available := item.size - item.get_theme_stylebox("normal").get_minimum_size()
	if item is CheckButton:
		available.x -= item.get_theme_icon("checked").get_width() + item.get_theme_constant("h_separation")
	if item is Button and item.icon and item.icon_alignment != HORIZONTAL_ALIGNMENT_CENTER:
		var limit := item.get_theme_constant("icon_max_width")
		available.x -= (minf(limit, item.icon.get_width()) if limit > 0 else item.icon.get_width()) + item.get_theme_constant("h_separation")
	var label := "%s '%s'" % [title, text.left(32)]
	for word: String in broken_words(item, text, font, pixels, available.x):
		check(false, "%s breaks the word '%s'" % [label, word])
	if item is RichTextLabel:
		check(item.get_content_height() <= item.size.y + 1, label + " clipped rich text")
		return
	if item is Label:
		check(item.get_line_count() <= item.get_visible_line_count(), label + " clipped lines")
	if item is LineEdit or item.autowrap_mode == TextServer.AUTOWRAP_OFF:
		check(natural.x <= available.x + 1, "%s needs %s of %s" % [label, natural.x, available.x])
	elif item is Button:
		var paragraph := TextParagraph.new()
		paragraph.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND \
				| TextServer.BREAK_ADAPTIVE | item.autowrap_trim_flags
		paragraph.line_spacing = item.get_theme_constant("line_spacing")
		paragraph.width = available.x
		paragraph.add_string(text, font, pixels)
		var needed := paragraph.get_size()
		check(needed.y <= available.y + 1 and needed.x <= available.x + 1,
				"%s button needs %s of %s" % [label, needed, available])


## The words that a wrapped text breaks inside. Japanese, Chinese and Thai have
## no spaces between words; in the other languages a line ends at a space or
## after a hyphen or slash.
func broken_words(item: Control, text: String, font: Font, pixels: int, width: float) -> PackedStringArray:
	var broken := PackedStringArray()
	if Texts.language in ["ja", "zh-Hans", "th"] or item is LineEdit:
		return broken
	var starts: Array[int] = []
	if item is RichTextLabel:
		for i: int in item.get_line_count():
			starts.append(item.get_line_range(i).x)
	elif item.autowrap_mode != TextServer.AUTOWRAP_OFF:
		var paragraph := TextParagraph.new()
		var flags := TextServer.BREAK_MANDATORY
		match item.autowrap_mode:
			TextServer.AUTOWRAP_ARBITRARY:
				flags |= TextServer.BREAK_GRAPHEME_BOUND
			TextServer.AUTOWRAP_WORD:
				flags |= TextServer.BREAK_WORD_BOUND
			TextServer.AUTOWRAP_WORD_SMART:
				flags |= TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
		paragraph.break_flags = flags | item.autowrap_trim_flags
		paragraph.width = width
		paragraph.add_string(text, font, pixels, item.language)
		for i: int in paragraph.get_line_count():
			starts.append(paragraph.get_line_range(i).x)
	var ends := " \t\n-‐–—/\u200b"
	for start: int in starts:
		if start <= 0 or start >= text.length() or ends.contains(text[start - 1]) or ends.contains(text[start]):
			continue
		var from := start
		while from > 0 and not ends.contains(text[from - 1]):
			from -= 1
		var to := start
		while to < text.length() and not ends.contains(text[to]):
			to += 1
		broken.append(text.substr(from, to - from))
	return broken
