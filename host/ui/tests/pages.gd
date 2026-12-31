extends RefCounted
## The host-owned snapshots drive all page actions and visible choices.

var runner: SceneTree


func _init(test_runner: SceneTree) -> void:
	runner = test_runner


func run(parent: Control) -> void:
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
	var dialog: Variant = runner._new_dialog(parent)
	dialog.open()
	await runner.process_frame
	var implemented := true
	for id in ["textures", "mods", "couch_play"]:
		var present: bool = dialog._place_pages[id].get_child_count() > 0
		runner.check(id + "-page-present", present)
		implemented = implemented and present
	dialog._show_help()
	runner.check("help-page-present", dialog._notice_scroll.visible)
	dialog.close()
	await runner.process_frame
	if not implemented:
		return
	await _textures(parent)
	await _textures_unknown_total(parent)
	await _mods(parent)
	await _late_mod_question(parent)
	await _mods_live_press(parent)
	await _mods_duplicate_id(parent)
	await _page_switch_scroll(parent)
	await _navigation_live_scroll(parent)
	await _notice_live_press(parent)
	for own_input in [false, true]:
		await _choice_live_press(parent, own_input)
		await _join_live_press(parent, own_input)
	await _texture_device_kinds(parent)
	await _couch_play(parent)
	await _help(parent)
	await _invalid_snapshots(parent)
	await _layout(parent)
	await _spacing(parent)
	await _scroll_gaps(parent)
	for own_input in [false, true]:
		for supplied in [0, 1, 2]:
			await _actions(parent, own_input, supplied)


func _sent(dialog: Control) -> Array[Dictionary]:
	var sent: Array[Dictionary] = []
	dialog.command.connect(func(name: String, args: Dictionary) -> void: sent.append({"name": name, "args": args}))
	return sent


func _last(sent: Array[Dictionary], name: String, args: Dictionary = {}) -> bool:
	return sent.back() == {"name": name, "args": args}


func _frames() -> void:
	for frame in 4:
		await runner.process_frame


func _textures(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var sent := _sent(dialog)
	dialog.open()
	dialog._choose_page("textures")
	var page: Variant = dialog._textures
	await _frames()
	runner.check("X2-none", page._status.text == dialog.text("textures.none")
		and page._action.get_meta("button_caption") == dialog.text("players.textures.prepare") and not page._bar.visible
		and sent.size() == 1)
	var prepare: Control = page._action
	prepare.grab_focus()
	dialog.accept()
	runner.check("X2-request-only", _last(sent, "prepare_textures") and dialog.sections.values.textures.state == "none")
	dialog.update("textures", runner.example("textures-running").value)
	await _frames()
	var cancel: Control = page._action
	runner.check("X3-running", page._status.text == dialog.text("textures.preparing")
		and page._progress.text == "1290 / 4032" and page._bar.value == 1290 and page._bar.max_value == 4032
		and page._explanation.text == dialog.text("textures.keep") and page._phones.get_child_count() == 2)
	cancel.grab_focus()
	var running: Dictionary = runner.example("textures-running").value
	running.done = 1300
	running.left = 2732
	dialog.update("textures", running)
	runner.check("X3-live-progress-focus", page._action == cancel and cancel.has_focus() and page._bar.value == 1300)
	await runner.process_frame
	dialog.accept()
	runner.check("X3-cancel-command", _last(sent, "cancel_textures") and dialog.sections.values.textures.state == "running")
	dialog.update("textures", runner.example("textures-cancelling").value)
	runner.check("X3-cancelling-no-action", page._status.text == dialog.text("textures.cancelling")
		and page._action == null and page._bar.visible)
	dialog._choose_page("players")
	runner.check("X3-empty-card-cancelling", dialog._players._hint.visible
		and not dialog._players._hint.find_child("Prepare", true, false).visible
		and dialog._players._hint.find_child("State", true, false).text == dialog.text("textures.cancelling"))
	dialog._choose_page("textures")
	for state in ["ready", "partial", "failed"]:
		var snapshot: Dictionary = runner.example("textures-" + state).value
		dialog.update("textures", snapshot)
		await _frames()
		runner.check("X4-X5-" + state, page._status.text == dialog.text("textures." + state)
			and page._bar.value == snapshot.done
			and page._action.get_meta("button_caption") == dialog.text("textures.check" if state == "ready" else "textures.retry")
			and page._remaining.visible == (state != "ready"))
		page._action.grab_focus()
		dialog.accept()
		runner.check("X4-X5-request-" + state, _last(sent, "prepare_textures") and dialog.sections.values.textures == snapshot)
	var older: Dictionary = runner.example("textures-none").value
	older.left = 17
	older.total = 25
	older.done = 8
	dialog.update("textures", older)
	runner.check("X6-older-cache", page._status.text == dialog.text("textures.new")
		and page._remaining.text == dialog.text("textures.left", {"count": 17}, 17))
	older.state = "partial"
	older.left = 0
	older.total = 0
	older.done = 0
	dialog.update("textures", older)
	runner.check("X6-older-cache-unknown-total", page._status.text == dialog.text("textures.new")
		and page._action.get_meta("button_caption") == dialog.text("players.textures.prepare") and not page._bar.visible)
	dialog.update("textures", runner.example("textures-unavailable").value)
	runner.check("X1-unavailable", not dialog._rail_entries.has("textures") and not page.is_visible_in_tree()
		and not dialog._players._hint.visible)
	dialog.close()
	await runner.process_frame
	dialog = runner._new_dialog(parent, {"solo": true})
	sent = _sent(dialog)
	dialog.update("couch_play", runner.example("couch_play-solo").value)
	dialog.update("textures", running)
	dialog.open()
	dialog._choose_page("textures")
	page = dialog._textures
	runner.check("X7-X8-reopening-solo-running", sent.size() == 1 and page._bar.value == 1300)
	running.done = 1500
	dialog.update("textures", running)
	runner.check("X8-solo-live-progress", page._bar.value == 1500)
	dialog.close()
	await runner.process_frame


func _textures_unknown_total(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var running: Dictionary = runner.example("textures-running").value
	running.done = 0
	running.total = 0
	running.left = 0
	dialog.update("textures", running)
	dialog.open()
	await _frames()
	var hint: Control = dialog._players._hint
	var value: Label = dialog._rail_entries.textures.get_node("Value")
	var progress: Label = hint.find_child("Progress", true, false)
	var bar: ProgressBar = hint.find_child("Bar", true, false)
	var cancel: Control = hint.find_child("Prepare", true, false)
	runner.check("textures-unknown-total-rail-preparing", value.text == dialog.text("textures.preparing"))
	runner.check("textures-unknown-total-card-hides-progress", not progress.visible and not bar.visible)
	cancel.grab_focus()
	await _frames()
	running.done = 10
	running.total = 100
	running.left = 90
	dialog.update("textures", running)
	await _frames()
	runner.check("textures-known-total-shows-progress", value.text == "10 / 100" and progress.visible
		and progress.text == "10 / 100" and bar.visible and bar.value == 10 and bar.max_value == 100)
	runner.check("textures-known-total-keeps-cancel-focus", cancel == hint.find_child("Prepare", true, false)
		and cancel.has_focus())
	running.state = "cancelling"
	running.done = 0
	running.total = 0
	running.left = 0
	dialog.update("textures", running)
	await _frames()
	runner.check("textures-cancelling-unknown-total-hides-progress", not progress.visible and not bar.visible
		and value.text == dialog.text("textures.cancelling"))
	dialog.close()
	await runner.process_frame


func _mods(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var sent := _sent(dialog)
	dialog.open()
	dialog._choose_page("mods")
	var page: Variant = dialog._mods
	await _frames()
	runner.check("D1-groups-and-count", page._optional.get_child_count() == 3 and page._always.get_child_count() == 2
		and dialog._rail_entries.mods.get_node("Value").text == "3")
	runner.check("D2-standing-copy", page._intro.text == dialog.text("mods.intro") + " " + runner.example("mods-all").value.note
		and page._footer.text == dialog.text("mods.footer"))
	var original: Dictionary = runner.example("mods-all").value
	var duplicate: Dictionary = original.duplicate(true)
	duplicate.entries.append(original.entries[0])
	duplicate.note = "Supplied note verbatim."
	dialog.update("mods", duplicate)
	runner.check("D1-unique-id", page._rows.size() == 3)
	runner.check("mod-note-verbatim", page._intro.text == dialog.text("mods.intro") + " " + duplicate.note)
	var letters: Variant = page._rows.letters
	var maps: Variant = page._rows.maps
	var locked: Variant = page._rows.levels
	locked.button.grab_focus()
	dialog.accept()
	runner.check("D6-locked-inert-tip", sent.size() == 1 and dialog._tip_owner == locked.button
		and locked._locked and locked.line.text == original.entries[2].line)
	maps.button.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check("D4-toggle-request-only", _last(sent, "toggle_mod", {"id": "maps"}) and maps._on)
	var ask: Dictionary = runner.example("mods-ask").value
	dialog.update("mods", ask)
	await _frames()
	runner.check("D5-question-names-and-focus", page._question.visible and not page._list.visible
		and page._names.text == "Better Fonts\nMap Notes" and page._confirm.has_focus())
	page._cancel.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check("D5-cancel-request", _last(sent, "cancel_mods") and page._asking)
	dialog.update("mods", original)
	runner.check("D5-cancel-returns-row", maps.button.has_focus() and not page._question.visible)
	dialog.update("mods", ask)
	await _frames()
	dialog.accept()
	runner.check("D5-confirm-request", _last(sent, "confirm_mods") and page._asking)
	var partial: Dictionary = runner.example("mods-partial").value
	dialog.update("mods", partial)
	runner.check("D3-D4-D5-ack", maps.button.has_focus() and not letters._on and maps._on
		and letters.line.text == "Off" and dialog._rail_entries.mods.get_node("Value").text == "2/3")
	maps.button.grab_focus()
	partial.entries[1].line = "Off, needed mod unavailable"
	partial.entries[1].on = false
	partial.entries[1].locked = true
	dialog.update("mods", partial)
	runner.check("D3-D6-held-row", page._rows.maps == maps and maps.get_parent() == page._optional and maps.button.has_focus()
		and not maps._on and maps._locked and dialog._tip_owner == maps.button)
	var count := sent.size()
	await runner.process_frame
	dialog.accept()
	runner.check("D6-held-inert", sent.size() == count)
	partial.entries[1].on = true
	partial.entries[1].line = "On, required"
	dialog.update("mods", partial)
	runner.check("D6-locked-on-regroup", maps.get_parent() == page._always and maps.button.has_focus() and maps._on)
	dialog.update("mods", runner.example("mods-unavailable").value)
	runner.check("D7-unavailable", dialog.visible and not dialog._rail_entries.has("mods") and not page.is_visible_in_tree())
	dialog.close()
	await runner.process_frame


func _mods_live_press(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var sent := _sent(dialog)
	dialog.update("mods", runner.example("mods-ask").value)
	dialog.open()
	dialog._choose_page("mods")
	await _frames()
	var page: Variant = dialog._mods
	var changed: Dictionary = runner.example("mods-ask").value
	changed.ask.names[0] = "Other Fonts"
	changed.entries[0].name = "Other Fonts"
	var count := sent.size()
	await runner._click(page._confirm.get_global_rect().get_center(), func() -> void:
		dialog.update("mods", changed))
	runner.check("mods-changed-question-voids-held-confirm", sent.size() == count)
	await _frames()
	await runner._click(page._confirm.get_global_rect().get_center())
	runner.check("mods-changed-question-fresh-confirm", sent.size() == count + 1 and _last(sent, "confirm_mods"))
	count = sent.size()
	changed.note = "Updated note"
	var confirm: Control = page._confirm
	await runner._click(confirm.get_global_rect().get_center(), func() -> void:
		dialog.update("mods", changed))
	runner.check("mods-unchanged-question-keeps-held-confirm", page._confirm == confirm
		and sent.size() == count + 1 and _last(sent, "confirm_mods"))
	dialog.set_pointer(false)
	for answer in ["_confirm", "_cancel"]:
		var focused: Control = page.get(answer)
		focused.grab_focus()
		await _frames()
		changed.ask.text += "?"
		dialog.update("mods", changed)
		await _frames()
		runner.check("mods-changed-question-keeps-focus-" + answer, page.get(answer).has_focus()
			and page.get(answer) != focused)
	var locked: Dictionary = runner.example("mods-all").value
	locked.entries[0].on = false
	locked.entries[0].locked = true
	locked.entries[0].line = "Needed by another mod"
	dialog.update("mods", locked)
	await _frames()
	var row: Variant = page._rows.letters
	var unlocked := locked.duplicate(true)
	unlocked.entries[0].locked = false
	unlocked.entries[0].line = "Off"
	count = sent.size()
	await runner._click(row.button.get_global_rect().get_center(), func() -> void:
		dialog.update("mods", unlocked))
	runner.check("mods-unlock-voids-held-press", sent.size() == count)
	await _frames()
	await runner._click(row.button.get_global_rect().get_center())
	runner.check("mods-unlock-fresh-click", sent.size() == count + 1 and _last(sent, "toggle_mod", {"id": "letters"}))
	dialog.set_pointer(false)
	dialog.update("mods", locked)
	row.button.grab_focus()
	await _frames()
	dialog.update("mods", unlocked)
	await _frames()
	runner.check("mods-unlock-keeps-focus-and-tip", row.button.has_focus() and dialog._tip_owner == row.button
		and row.button.get_meta("tip").text == "Off")
	dialog.close()
	await runner.process_frame


func _mods_duplicate_id(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var sent := _sent(dialog)
	var data: Dictionary = runner.example("mods-all").value
	var duplicate: Dictionary = data.entries[2].duplicate(true)
	duplicate.locked = false
	data.entries.append(duplicate)
	dialog.update("mods", data)
	dialog.open()
	dialog._choose_page("mods")
	await _frames()
	var row: Variant = dialog._mods._rows.levels
	row.button.grab_focus()
	dialog.accept()
	runner.check("mods-duplicate-locked-first-inert", row._locked and row.get_parent() == dialog._mods._always
		and sent.size() == 1)
	data.entries[2].locked = false
	data.entries[3].locked = true
	dialog.update("mods", data)
	await _frames()
	row.button.grab_focus()
	var count := sent.size()
	dialog.accept()
	runner.check("mods-duplicate-unlocked-first-toggles", not row._locked and row.get_parent() == dialog._mods._optional
		and sent.size() == count + 1 and _last(sent, "toggle_mod", {"id": "levels"}))
	dialog.close()
	await runner.process_frame


func _page_switch_scroll(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var players: Dictionary = runner.example("players-playing").value
	var mods: Dictionary = runner.example("mods-all").value
	for i in 12:
		var person: Dictionary = players.people[0].duplicate(true)
		person.id = "extra%d" % i
		players.people.append(person)
		mods.entries.append({"id": str(i), "name": "Extra mod %d" % i, "on": true, "locked": false, "line": "On"})
	dialog.update("players", players)
	dialog.update("mods", mods)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	dialog.set_pointer(true)
	await _frames()
	dialog._notice_scroll.scroll_vertical = 400
	await _frames()
	var entry: Control = dialog._rail_entries.mods
	await runner._click(entry.get_global_rect().get_center())
	await _frames()
	runner.check("page-switch-starts-at-top", dialog.selected_page == "mods" and dialog._notice_scroll.scroll_vertical == 0
		and dialog._notice_scroll.get_global_rect().encloses(dialog._mods._intro.get_global_rect()))
	dialog._notice_scroll.scroll_vertical = 100
	await _frames()
	await runner._click(entry.get_global_rect().get_center())
	await _frames()
	runner.check("page-reselect-keeps-offset", dialog._notice_scroll.scroll_vertical == 100)
	dialog.close()
	await runner.process_frame


func _couch_play(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent, {"solo": true})
	var sent := _sent(dialog)
	dialog.update("couch_play", runner.example("couch_play-off").value)
	dialog.update("code", runner.example("code-off").value)
	dialog.open()
	await _frames()
	var page: Variant = dialog._couch_play
	runner.check("S1-first-no-mods", dialog.selected_page == "couch_play" and not dialog._rail_entries.has("mods")
		and dialog._rail_entries.has("textures"))
	runner.check("S2-all-modes", page._rows.size() == 3 and page._rows.off._on and not page._rows.solo._on and not page._rows.all._on
		and page._rows.solo.line.text == "Your single player runs, with pause and settings.")
	runner.check("S3-code-action", not dialog._qr.visible and not dialog._copy.visible and not dialog._help.visible
		and dialog._code_play_icon.visible and dialog._code_action.visible)
	await runner._click(dialog._code_action.get_global_rect().get_center())
	runner.check("S3-enable-command", _last(sent, "code_action", {"id": "enable_couch_play"}) and page._rows.off._on)
	dialog.set_pointer(false)
	dialog.update("couch_play", runner.example("couch_play-solo").value)
	dialog.update("code", runner.example("code-ready").value)
	runner.check("S3-enabled-code", dialog._qr.visible and dialog._copy.visible and dialog._help.visible and page._rows.solo._on)
	var all: Variant = page._rows.all
	all.button.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check("S4-mode-request-only", _last(sent, "set_couch_play", {"id": "all"}) and page._rows.solo._on and not all._on)
	dialog.update("couch_play", runner.example("couch_play-all").value)
	runner.check("S4-mode-ack", all._on and not page._rows.solo._on and all.button.has_focus()
		and dialog._rail_entries.couch_play.get_node("Value").text == "Every screen")
	dialog.update("couch_play", runner.example("couch_play-unavailable").value)
	runner.check("S1-unavailable-mods-return", not dialog._rail_entries.has("couch_play") and dialog._rail_entries.has("mods"))
	dialog.close()
	await runner.process_frame


func _help(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.open()
	dialog._choose_page("mods")
	dialog._help.grab_focus()
	await runner.process_frame
	dialog.accept()
	await _frames()
	runner.check("help-five-steps", dialog._help_page.get_child_count() == 5 and dialog._back.has_focus()
		and dialog._help_page.get_child(0).find_child("Title", true, false).text == dialog.text("help.step1.title"))
	runner.check("help-back-transparent", dialog._back.get_theme_stylebox("normal") is StyleBoxEmpty
		and dialog._back.get_theme_stylebox("hover") is StyleBoxFlat)
	dialog.setup({"help": [{"title": "Extra title", "text": "Extra text"}]})
	runner.check("help-extra-verbatim", dialog._help_page.get_child_count() == 6 and dialog._back.has_focus()
		and dialog._help_page.get_child(5).find_child("Title", true, false).text == "Extra title"
		and dialog._help_page.get_child(5).find_child("Text", true, false).text == "Extra text")
	dialog.cancel()
	runner.check("help-back-page", dialog.selected_page == "mods" and not dialog._help_open and dialog._help.has_focus())
	var mods: Dictionary = runner.example("mods-all").value
	for i in 24:
		mods.entries.append({"id": str(i), "name": "Extra mod %d" % i, "on": true, "locked": false, "line": "On"})
	dialog.update("mods", mods)
	await _frames()
	dialog._notice_scroll.scroll_vertical = 240
	await _frames()
	var scroll: int = dialog._notice_scroll.scroll_vertical
	dialog._show_help()
	await _frames()
	runner.check("help-starts-at-top", dialog._notice_scroll.scroll_vertical == 0)
	dialog._hide_help()
	await _frames()
	runner.check("help-restores-scroll", scroll > 0 and dialog._notice_scroll.scroll_vertical == scroll)
	dialog.close()
	await runner.process_frame


func _invalid_snapshots(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.update("couch_play", runner.example("couch_play-solo").value)
	dialog.open()
	for section in ["textures", "mods", "couch_play"]:
		var before: Dictionary = dialog.sections.values[section]
		var invalid := before.duplicate(true)
		match section:
			"textures": invalid.done = "0"
			"mods": invalid.entries[0].on = "true"
			"couch_play": invalid.mode = 1
		dialog.update(section, invalid)
		runner.check("page-reject-" + section, dialog.sections.values[section] == before)
	dialog.close()
	await runner.process_frame


func _fits(node: Control, width: Rect2) -> bool:
	if not node.is_visible_in_tree():
		return true
	if node is Label:
		if node.text.is_empty():
			return true
		var rect := node.get_global_rect()
		return rect.position.x >= width.position.x - 1 and rect.end.x <= width.end.x + 1 \
			and node.size.y + 1 >= node.get_minimum_size().y
	for child in node.get_children():
		if child is Control and not _fits(child, width):
			return false
	return true


func _gap(first: Control, second: Control, unit: float) -> float:
	return (second.get_global_rect().position.y - first.get_global_rect().end.y) / unit


func _pair_gap(title: Control, line: Control, unit: float) -> bool:
	var gap := _gap(title, line, unit)
	return gap >= 3 and gap <= 5


func _items_spaced(items: Control, title: String, line: String, unit: float) -> bool:
	var previous: Control
	for row in items.get_children():
		if not _pair_gap(row.find_child(title, true, false), row.find_child(line, true, false), unit):
			return false
		if previous != null:
			var gap := _gap(previous, row, unit)
			if gap < 24 or gap > 28:
				return false
		previous = row
	return true


func _spacing(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.set_pointer(true)
	dialog.open()
	for dimensions in [Vector2(1920, 1080), Vector2(1680, 1260)]:
		runner.root.size = Vector2i(dimensions)
		parent.size = dimensions
		dialog.update("players", runner.example("players-empty").value)
		dialog.update("textures", runner.example("textures-none").value)
		dialog._choose_page("players")
		await _frames()
		var u: float = dialog.unit
		runner.check("join-step-spacing-%s" % dimensions, _items_spaced(dialog._players._intro, "Title", "Text", u))
		dialog._show_help()
		await _frames()
		runner.check("help-step-spacing-%s" % dimensions, _items_spaced(dialog._help_page, "Title", "Text", u))
		dialog._hide_help()
		dialog.update("players", runner.example("players-playing").value)
		await _frames()
		var hint: Control = dialog._players._hint
		runner.check("phone-hint-pair-spacing-%s" % dimensions, _pair_gap(hint.find_child("Title", true, false), hint.find_child("Text", true, false), u))
		dialog.update("textures", runner.example("textures-running").value)
		dialog._choose_page("textures")
		await _frames()
		var textures: Variant = dialog._textures
		runner.check("phone-benefit-spacing-%s" % dimensions, _items_spaced(textures._phones, "Name", "Kind", u))
		runner.check("texture-section-spacing-%s" % dimensions,
			_gap(textures._description, textures._who, u) >= 24
			and _gap(textures._description, textures._who, u) > _gap(textures._who, textures._phones, u)
			and _gap(textures._what, textures._description, u) < _gap(textures._description, textures._who, u))
		dialog.update("mods", runner._five_mods())
		dialog._choose_page("mods")
		await _frames()
		if dimensions == Vector2(1920, 1080):
			var bar: VScrollBar = dialog._notice_scroll.get_v_scroll_bar()
			runner.check("five-mods-fit-without-scroll", not bar.visible and dialog._mods.size.y <= dialog._notice_scroll.size.y)
			runner.check("mods-right-edge", absf(dialog._mods.get_global_rect().end.x - dialog.close_button.get_global_rect().end.x) <= 1)
			var compact := true
			for group in [dialog._mods._optional, dialog._mods._always]:
				for index in range(1, group.get_child_count() - 1):
					var row: Control = group.get_child(index)
					var stride := row.size.y / u + _gap(row, group.get_child(index + 1), u)
					compact = compact and stride >= 88 and stride <= 106 and _gap(row, group.get_child(index + 1), u) >= 15.9
			runner.check("mod-row-height-with-gaps", compact)
			var mods: Variant = dialog._mods
			runner.check("mod-section-spacing", _gap(mods._intro, mods._optional.get_child(0), u) > _gap(mods._optional.get_child(0), mods._optional.get_child(1), u)
				and _gap(mods._optional, mods._always.get_child(0), u) > _gap(mods._always.get_child(0), mods._always.get_child(1), u))
	dialog.close()
	await runner.process_frame


func _scroll_gaps(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var players: Dictionary = runner.example("players-playing").value
	var textures: Dictionary = runner.example("textures-running").value
	var mods: Dictionary = runner._five_mods()
	var modes: Dictionary = runner.example("couch_play-solo").value
	var extra: Array = []
	for index in 20:
		players.people.append({"id": str(index), "name": "Player %d" % index, "line": "Playing"})
		textures.phones.append({"name": "Phone %d" % index, "kind": "phone"})
		mods.entries.append({"id": str(index), "name": "Extra mod %d" % index, "on": true, "locked": false, "line": "On"})
		modes.modes.append({"id": str(index), "title": "Mode %d" % index, "text": "Description"})
		extra.append({"title": "Extra step %d" % index, "text": "Description"})
	dialog.update("players", players)
	dialog.update("textures", textures)
	dialog.update("mods", mods)
	dialog.setup({"help": extra})
	dialog.set_pointer(true)
	dialog.open()
	for dimensions in [Vector2(1920, 1080), Vector2(1680, 1260)]:
		runner.root.size = Vector2i(dimensions)
		parent.size = dimensions
		for id in ["players", "textures", "mods", "couch_play", "help"]:
			if id == "couch_play":
				dialog.update("couch_play", modes)
			if id == "help":
				dialog._show_help()
			else:
				dialog._choose_page(id)
			await _frames()
			var bar: VScrollBar = dialog._notice_scroll.get_v_scroll_bar()
			var content: Control = dialog._help_page if id == "help" else dialog._place_pages[id]
			var gap: float = (bar.get_global_rect().position.x - content.get_global_rect().end.x) / dialog.unit
			runner.check("page-scrollbar-gap-%s-%s" % [id, dimensions], bar.visible and gap >= 11.9)
		dialog._hide_help()
		dialog.update("couch_play", runner.example("couch_play-unavailable").value)
	dialog.close()
	await runner.process_frame
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)


func _layout(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.update("textures", runner.example("textures-running").value)
	dialog.open()
	for dimensions in [Vector2(1920, 1080), Vector2(1680, 1260)]:
		runner.root.size = Vector2i(dimensions)
		parent.size = dimensions
		for id in ["textures", "mods"]:
			dialog._choose_page(id)
			await _frames()
			var content: Control = dialog._place_pages[id]
			runner.check("page-labels-fit-%s-%s" % [id, dimensions], _fits(content, dialog.page_body.get_global_rect()))
			if id == "mods":
				for row in dialog._mods._rows.values():
					runner.check("mod-row-separated-%s-%s" % [row.title.text, dimensions],
						not row.title.get_global_rect().intersects(row.mark.get_global_rect())
						and not row.line.get_global_rect().intersects(row.mark.get_global_rect()))
			else:
				runner.check("texture-progress-columns-%s" % dimensions,
					not dialog._textures._status.get_global_rect().intersects(dialog._textures._progress.get_global_rect()))
		dialog._show_help()
		await _frames()
		runner.check("help-labels-fit-%s" % dimensions, _fits(dialog._help_page, dialog.page_body.get_global_rect()))
		dialog._hide_help()
		dialog.update("couch_play", runner.example("couch_play-solo").value)
		dialog._choose_page("couch_play")
		await _frames()
		runner.check("couch-labels-fit-%s" % dimensions, _fits(dialog._couch_play, dialog.page_body.get_global_rect()))
		if "accessibility_name" in dialog.close_button:
			var named := true
			for control in dialog._focus_order():
				named = named and not str(control.get("accessibility_name")).is_empty()
			runner.check("page-accessible-%s" % dimensions, named)
		dialog.update("couch_play", runner.example("couch_play-unavailable").value)
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
	dialog.close()
	await runner.process_frame


func _factory(_role: String, caption: String) -> Button:
	var button := Button.new()
	button.text = caption
	return button


func _actions(parent: Control, own_input: bool, supplied: int) -> void:
	var options := {"own_input": own_input}
	if supplied == 1:
		options["make_button"] = _factory
	elif supplied == 2:
		options["make_button"] = runner._binding_factory(false)
	var dialog: Variant = runner._new_dialog(parent, options)
	var sent := _sent(dialog)
	var prefix := "pages-%s-%d-" % [own_input, supplied]
	dialog.open()
	dialog._choose_page("textures")
	await _frames()
	var page: Variant = dialog._textures
	var prepare: Control = page._action
	await runner._click(prepare.get_global_rect().get_center())
	runner.check(prefix + "prepare-mouse-once", sent.size() == 2 and _last(sent, "prepare_textures"))
	await _frames()
	await runner._click(prepare.get_global_rect().get_center(), func() -> void:
		dialog.update("textures", runner.example("textures-running").value))
	runner.check(prefix + "held-command-change-inert", sent.size() == 2 and page._action != prepare)
	await _frames()
	var cancel: Control = page._action
	var running: Dictionary = runner.example("textures-running").value
	running.done = 1340
	await runner._click(cancel.get_global_rect().get_center(), func() -> void: dialog.update("textures", running))
	runner.check(prefix + "cancel-live-update-once", sent.size() == 3 and _last(sent, "cancel_textures"))
	dialog._choose_page("mods")
	await _frames()
	page = dialog._mods
	var row: Control = page._rows.maps.button
	await runner._click(row.get_global_rect().get_center())
	runner.check(prefix + "toggle-mouse-once", sent.size() == 4 and _last(sent, "toggle_mod", {"id": "maps"}))
	dialog.update("mods", runner.example("mods-ask").value)
	await _frames()
	var confirm: Control = page._confirm
	await runner._click(confirm.get_global_rect().get_center())
	runner.check(prefix + "confirm-mouse-once", sent.size() == 5 and _last(sent, "confirm_mods"))
	await _frames()
	await runner._click(page._cancel.get_global_rect().get_center())
	runner.check(prefix + "cancel-mouse-once", sent.size() == 6 and _last(sent, "cancel_mods"))
	dialog.update("mods", runner.example("mods-all").value)
	dialog.set_pointer(false)
	row.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check(prefix + "keyboard-accept-once", sent.size() == 7 and _last(sent, "toggle_mod", {"id": "maps"}))
	dialog.close()
	await runner.process_frame


func _choice_live_press(parent: Control, own_input: bool) -> void:
	var dialog: Variant = runner._new_dialog(parent, {"own_input": own_input})
	var sent := _sent(dialog)
	var mods: Dictionary = runner.example("mods-all").value
	dialog.update("mods", mods)
	dialog.open()
	dialog._choose_page("mods")
	await _frames()
	var row: Variant = dialog._mods._rows.letters
	var prefix := "choice-live-%s-" % own_input
	for on in [false, true]:
		var count := sent.size()
		dialog.set_pointer(true)
		await runner._click(row.button.get_global_rect().get_center(), func() -> void:
			mods.entries[0].on = on
			dialog.update("mods", mods))
		runner.check(prefix + "toggle-changed-%s" % on, sent.size() == count)
		await _frames()
		dialog.set_pointer(false)
		row.button.grab_focus()
		await _frames()
		mods.entries[0].on = not on
		dialog.update("mods", mods)
		await _frames()
		runner.check(prefix + "toggle-focus-%s" % on, row.button.has_focus() and dialog._tip_owner == row.button)
		mods.entries[0].on = on
		dialog.update("mods", mods)
		await _frames()
	var button: Control = row.button
	var count := sent.size()
	dialog.set_pointer(true)
	await runner._click(button.get_global_rect().get_center(), func() -> void:
		mods.note = "A changed note"
		dialog.update("mods", mods))
	runner.check(prefix + "toggle-unchanged", row.button == button and sent.size() == count + 1 and _last(sent, "toggle_mod", {"id": "letters"}))
	var couch: Dictionary = runner.example("couch_play-solo").value
	dialog.update("couch_play", couch)
	dialog._choose_page("couch_play")
	await _frames()
	row = dialog._couch_play._rows.all
	for mode in ["all", "solo"]:
		count = sent.size()
		await runner._click(row.button.get_global_rect().get_center(), func() -> void:
			couch.mode = mode
			dialog.update("couch_play", couch))
		runner.check(prefix + "radio-changed-" + mode, sent.size() == count)
		await _frames()
	button = row.button
	count = sent.size()
	await runner._click(button.get_global_rect().get_center(), func() -> void:
		couch.modes[0].text += "?"
		dialog.update("couch_play", couch))
	runner.check(prefix + "radio-unchanged", row.button == button and sent.size() == count + 1 and _last(sent, "set_couch_play", {"id": "all"}))
	dialog.set_pointer(false)
	row.button.grab_focus()
	await _frames()
	couch.mode = "all"
	dialog.update("couch_play", couch)
	await _frames()
	runner.check(prefix + "radio-focus", row.button.has_focus() and dialog._tip_owner == row.button)
	dialog.close()
	await runner.process_frame


func _join_live_press(parent: Control, own_input: bool) -> void:
	var dialog: Variant = runner._new_dialog(parent, {"own_input": own_input})
	var sent := _sent(dialog)
	dialog.open()
	dialog.set_pointer(true)
	await _frames()
	var count := sent.size()
	var code: Dictionary = runner.example("code-ready").value
	var prefix := "join-live-%s-" % own_input
	await runner._click(dialog._copy.get_global_rect().get_center(), func() -> void:
		code.copy += "new"
		dialog.update("code", code))
	runner.check(prefix + "copy-changed", sent.size() == count)
	await _frames()
	var copy: Control = dialog._copy
	count = sent.size()
	await runner._click(copy.get_global_rect().get_center(), func() -> void:
		dialog.update("players", runner.example("players-playing").value))
	runner.check(prefix + "copy-unchanged", dialog._copy == copy and sent.size() == count + 1 and _last(sent, "copy", {"text": code.copy}))
	await _frames()
	dialog.set_pointer(false)
	copy.grab_focus()
	code.copy += "again"
	dialog.update("code", code)
	await _frames()
	runner.check(prefix + "copy-idle-focus-order", dialog._copy == copy and copy.has_focus() and dialog._left_order().find(copy) < dialog._left_order().find(dialog._help))
	dialog.set_pointer(true)
	for section in ["networks", "ways"]:
		var data: Dictionary = runner.example("networks-list" if section == "networks" else "ways-setup").value
		dialog.update(section, data)
		dialog._open_list(section)
		await _frames()
		count = sent.size()
		var row: Control = dialog._list_entries[0]
		await runner._click(row.get_global_rect().get_center(), func() -> void:
			data.entries[0].line += "?"
			dialog.update(section, data))
		runner.check(prefix + section + "-changed", sent.size() == count and dialog._list_section.is_empty())
		dialog._open_list(section)
		await _frames()
		row = dialog._list_entries[0]
		await runner._click(row.get_global_rect().get_center(), func() -> void:
			dialog.update(section, data))
		runner.check(prefix + section + "-unchanged", sent.size() == count + 1 and _last(sent, "choose_network" if section == "networks" else "choose_way", {"id": data.entries[0].id}))
	dialog._open_list("ways")
	await _frames()
	count = sent.size()
	var ways: Dictionary = runner.example("ways-setup").value
	var setup: Control = dialog._list_entries[2].get_node("Setup")
	await runner._click(setup.get_global_rect().get_center(), func() -> void:
		ways.entries[2].setup = null
		dialog.update("ways", ways))
	runner.check(prefix + "setup-changed", sent.size() == count and dialog._list_section.is_empty())
	dialog.update("code", runner.example("code-off").value)
	await _frames()
	var code_off: Dictionary = runner.example("code-off").value
	await runner._click(dialog._code_action.get_global_rect().get_center(), func() -> void:
		code_off.action.id = "changed"
		dialog.update("code", code_off))
	runner.check(prefix + "code-action-changed", sent.size() == count)
	await _frames()
	await runner._click(dialog._code_action.get_global_rect().get_center(), func() -> void:
		code_off.text += "?"
		dialog.update("code", code_off))
	runner.check(prefix + "code-action-unchanged", sent.size() == count + 1 and _last(sent, "code_action", {"id": "changed"}))
	dialog._choose_page("textures")
	dialog.update("textures", runner.example("textures-ready").value)
	await _frames()
	count = sent.size()
	await runner._click(dialog._textures._action.get_global_rect().get_center(), func() -> void:
		dialog.update("textures", runner.example("textures-failed").value))
	runner.check(prefix + "textures-check-changes-to-retry", sent.size() == count)
	dialog.close()
	await runner.process_frame


func _notice_live_press(parent: Control) -> void:
	for own_input in [false, true]:
		var dialog: Variant = runner._new_dialog(parent, {"own_input": own_input})
		var sent := _sent(dialog)
		var notices: Array = runner.example("notices-info").value
		dialog.update("notices", notices)
		dialog.update("players", runner.example("players-problem").value)
		dialog.open()
		var untitled: Dictionary = notices[0].duplicate(true)
		untitled.title = ""
		dialog.update("notices", [untitled])
		runner.check("notice-without-title", not (dialog._notice_stack.get_child(0).get_child(0).get_node("Title") as Label).visible)
		dialog.update("notices", notices)
		await _frames()
		var action: Control = dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0)
		var two: Dictionary = notices[0].duplicate(true)
		two.id = "two"
		var three: Dictionary = two.duplicate(true)
		three.id = "three"
		for snapshot in [[notices[0], two, three], [notices[0], three, two], [notices[0], two], notices]:
			dialog.set_pointer(false)
			action.grab_focus()
			dialog.update("notices", snapshot)
			await _frames()
			runner.check("notice-live-focus-%s-%d" % [own_input, snapshot.size()], is_instance_valid(action) and action.has_focus())
			action = dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0)
		for snapshot in [[notices[0], two, three], [notices[0], three, two], [notices[0], two], notices]:
			dialog.set_pointer(true)
			var count := sent.size()
			await runner._click(action.get_global_rect().get_center(), func() -> void:
				dialog.update("notices", snapshot))
			runner.check("notice-live-held-%s-%d" % [own_input, snapshot.size()], sent.size() == count + 1 and _last(sent, "notice_action", {"id": "info", "action": "continue"}))
			action = dialog._notice_stack.get_child(0).get_child(0).get_node("Actions").get_child(0)
		var changed: Array = notices.duplicate(true)
		changed[0].actions[0].text = "Retry"
		var count := sent.size()
		await runner._click(action.get_global_rect().get_center(), func() -> void:
			dialog.update("notices", changed))
		runner.check("notice-live-changed-%s" % own_input, sent.size() == count)
		dialog.close()
		await runner.process_frame


func _navigation_live_scroll(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var people: Dictionary = runner.example("players-playing").value
	var mods: Dictionary = runner.example("mods-all").value
	for i in 35:
		var person: Dictionary = people.people[0].duplicate(true)
		person.id = "extra%d" % i
		people.people.append(person)
		mods.entries.append({"id": str(i), "name": "Extra mod %d" % i, "on": true, "locked": false, "line": "On"})
	dialog.update("players", people)
	dialog.update("mods", mods)
	dialog.open()
	dialog.set_pointer(true)
	await _frames()
	dialog._notice_scroll.scroll_vertical = 450
	await _frames()
	dialog._show_help()
	people.people[0].line += "?"
	dialog.update("players", people)
	await _frames()
	runner.check("navigation-help-open-update", dialog._help_open and dialog._notice_scroll.scroll_vertical == 0)
	dialog._hide_help()
	people.people[0].line += "?"
	dialog.update("players", people)
	await _frames()
	runner.check("navigation-help-back-update", dialog._notice_scroll.scroll_vertical == 450)
	dialog._notice_scroll.scroll_vertical = 450
	await _frames()
	dialog._choose_page("mods")
	people.people[0].line += "?"
	dialog.update("players", people)
	await _frames()
	runner.check("navigation-page-update", dialog.selected_page == "mods" and dialog._notice_scroll.scroll_vertical == 0)
	dialog.close()
	await runner.process_frame


func _texture_device_kinds(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.update("players", runner.example("players-playing").value)
	dialog.open()
	await _frames()
	var data: Dictionary = runner.example("textures-none").value
	for kind in ["phone", "tablet", "pc", "unknown"]:
		data.phones = [{"name": "Leo", "kind": kind}]
		dialog.update("textures", data)
		await _frames()
		var supported: bool = kind in ["phone", "tablet"]
		var hint: Control = dialog._players._hint
		runner.check("texture-device-hint-" + kind, hint.visible == supported and (not supported or hint.find_child("Title", true, false).text == "Leo joined with a " + kind))
		runner.check("texture-benefit-" + kind, dialog._textures._phones.get_child_count() == int(supported) and dialog._textures._who.get_parent().visible == supported)
	data.phones = [{"name": "Leo", "kind": "phone"}, {"name": "PC", "kind": "pc"}]
	dialog.update("textures", data)
	runner.check("texture-newest-supported", dialog._players._hint.find_child("Title", true, false).text == "Leo joined with a phone" and dialog._textures._phones.get_child_count() == 1)
	dialog.close()
	await runner.process_frame

func _late_mod_question(parent: Control) -> void:
	runner.root.size = Vector2i(1680, 1260)
	parent.size = Vector2(1680, 1260)
	var dialog: Variant = runner._new_dialog(parent)
	var sent := _sent(dialog)
	var data: Dictionary = runner.example("mods-all").value
	var ask: Dictionary = runner.example("mods-ask").value.ask
	for i in 35:
		var title := "Extra mod %d" % i
		data.entries.append({"id": str(i), "name": title, "on": true, "locked": false, "line": "On"})
		ask.names.append(title)
	dialog.update("mods", data)
	dialog.open()
	dialog._choose_page("mods")
	await _frames()
	var page: Variant = dialog._mods
	var row: Control = page._rows.letters.button
	dialog._focus_target(row)
	await _frames()
	dialog.accept()
	runner.check("late-mod-question-request", _last(sent, "toggle_mod", {"id": "letters"}))
	dialog.move(Vector2.LEFT)
	await _frames()
	var question := data.duplicate(true)
	question.ask = ask
	dialog.update("mods", question)
	await _frames()
	await _frames()
	var view: Rect2 = dialog._notice_scroll.get_global_rect()
	runner.check("late-mod-question-answer-in-view", page._confirm.has_focus()
		and view.encloses(page._confirm.get_global_rect()))
	dialog.accept()
	await _frames()
	runner.check("late-mod-question-confirm", _last(sent, "confirm_mods"))
	dialog.update("mods", data)
	await _frames()
	await _frames()
	runner.check("late-mod-question-return-in-view", row.has_focus() and view.encloses(row.get_global_rect()))
	dialog.close()
	await runner.process_frame
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
