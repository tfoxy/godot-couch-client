extends RefCounted
## Players page behavior, including the mod's supplied control forms and live snapshots.

var runner: SceneTree


func _init(test_runner: SceneTree) -> void:
	runner = test_runner


func run(parent: Control) -> void:
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
	var dialog: Variant = runner._new_dialog(parent)
	var sent: Array[Dictionary] = []
	dialog.command.connect(func(name: String, args: Dictionary) -> void: sent.append({"name": name, "args": args}))
	dialog.open()
	await runner.process_frame
	var page: Variant = dialog.get("_players")
	runner.check("players-page-present", is_instance_valid(page))
	if page == null:
		dialog.close()
		await runner.process_frame
		return
	runner.check("C1-empty-join-steps", dialog.heading.text == dialog.text("players.join")
		and page._intro.visible and page._intro.get_child_count() == 3 and page._hint.visible
		and dialog.pages[0].value == dialog.text("players.empty") and page._rows.is_empty())
	runner.check("unreached-hidden", not page._unreached.visible)
	var unreached: Dictionary = runner.example("players-empty").value.duplicate(true)
	unreached.unreached = true
	dialog.update("players", unreached)
	runner.check("unreached-line-below-steps", page._unreached.visible and page._intro.visible and page._unreached.text.contains(dialog.text("help"))
		and page._intro.get_index() < page._unreached.get_index() and page._unreached.get_index() < page._hint.get_index()
		and dialog.pages[0].value == dialog.text("players.empty"))
	dialog.update("players", runner.example("players-empty").value)
	dialog.setup({"solo": true})
	runner.check("empty-solo-heading", dialog.heading.text == dialog.text("players.solo"))
	dialog.update("textures", runner.example("textures-unavailable").value)
	runner.check("no-textures-hint-when-unavailable", not page._hint.visible)
	dialog.update("textures", runner.example("textures-none").value)
	await runner.process_frame
	var prepare: Control = page._hint.find_child("Prepare", true, false)
	await runner._click(prepare.get_global_rect().get_center())
	runner.check("empty-prepare-command", sent.back() == {"name": "prepare_textures", "args": {}})
	dialog.set_pointer(false)
	var playing: Dictionary = runner.example("players-playing").value
	dialog.update("players", playing)
	await runner.process_frame
	runner.check("C2-C3-people-order", page._rows.size() == 3 and not page._intro.visible
		and page._rows["person:marta"].get_index() < page._rows["person:leo"].get_index()
		and page._rows["person:leo"].get_index() < page._rows["person:new"].get_index())
	runner.check("C4-choosing-name", _header(page, "person:new").get_node("Title").text == dialog.text("players.choosing"))
	runner.check("C5-device-icon-and-stage", _header(page, "person:leo").get_node("Icon").texture == dialog.icon_texture("phone")
		and _header(page, "person:leo").get_node("Line").text.contains("step 3 of 6")
		and _header(page, "person:leo").get_node("Icon").modulate == dialog.colours.muted
		and _header(page, "person:leo").get_node("Line").get_theme_color("font_color") == dialog.colours.muted)
	runner.check("phone-hint-newest", page._hint.visible and page._hint.find_child("Title", true, false).text == "Marta joined with a tablet")
	dialog.update("textures", runner.example("textures-ready").value)
	var marta := _header(page, "person:marta")
	marta.grab_focus()
	await runner.process_frame
	dialog.accept()
	await runner.process_frame
	runner.check("C4-C7-completed-devices", page._open_key == "person:marta" and page._detail.get_child_count() == 2
		and page._detail.get_child(0).has_node("Complete") and page._detail.get_child(1).has_node("Complete")
		and page._timer.is_stopped())
	var leo := _header(page, "person:leo")
	leo.grab_focus()
	await runner.process_frame
	dialog.accept()
	for frame in 3:
		await runner.process_frame
	var untimed: Dictionary = playing.duplicate(true)
	for person in untimed.people:
		for device in person.devices:
			device.erase("since_s")
	dialog.update("players", untimed)
	await runner.process_frame
	runner.check("C6-no-seconds-without-age", page._clocks.is_empty() and page._timer.is_stopped()
		and page._detail.find_child("Progress", true, false).text == page._progress(untimed.people[1].devices[0]))
	dialog.update("players", playing)
	for frame in 3:
		await runner.process_frame
	var clock: Label = page._clocks[0].label
	var time_before := clock.text
	await runner.create_timer(1.1).timeout
	runner.check("C6-C7-visible-device-timer", page._open_key == "person:leo" and clock.text != time_before
		and clock.text.contains("step 3 of 6") and not page._timer.is_stopped())
	dialog._choose_page("mods")
	runner.check("timer-stops-on-page-switch", page._timer.is_stopped())
	dialog._choose_page("players")
	await _frames()
	runner.check("timer-restarts-on-return", not page._timer.is_stopped()
		and dialog._notice_scroll.get_global_rect().intersects(clock.get_global_rect()))
	var problems: Dictionary = runner.example("players-problem").value
	dialog.update("players", problems)
	runner.check("C10-user-row-stays-open", page._open_key == "person:leo" and page._rows.size() == 4)
	dialog.close()
	await runner.process_frame
	await _problem(parent)
	await _report_live_update(parent)
	await _report_navigation_update(parent)
	await _problem_changed_action(parent)
	await _held_binding_updates(parent)
	await _keyboard_pad_open_and_scroll(parent)
	await _pointer_open(parent)
	await _notice_timer(parent)
	await _copy_feedback(parent)
	await _copy_feedback_content(parent)
	await _report_withdrawn(parent)
	await _device_timer_rows(parent)
	await _tones(parent)
	for own_input in [false, true]:
		for supplied in [0, 1, 2]:
			await _actions(parent, own_input, supplied)
	await _large(parent)


func _header(page: Variant, key: String) -> BaseButton:
	return page._rows[key] as BaseButton


func _action(page: Variant, key: String) -> Control:
	for button in page._detail.get_node("Actions").get_children():
		if button.get_meta("key") == key:
			return button
	return null


func _problem(parent: Control) -> void:
	var report_calls: Array[String] = []
	var report := func(id: String) -> String:
		report_calls.append(id)
		return "English diagnostic report\n".repeat(200)
	var dialog: Variant = runner._new_dialog(parent, {"report": report})
	var sent: Array[Dictionary] = []
	dialog.command.connect(func(name: String, args: Dictionary) -> void: sent.append({"name": name, "args": args}))
	var data: Dictionary = runner.example("players-problem").value
	dialog.update("players", data)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.update("notices", runner.example("notices-warn").value)
	dialog.open()
	for frame in 3:
		await runner.process_frame
	var page: Variant = dialog.get("_players")
	var header := _header(page, "problem:blocked")
	var person := _header(page, "person:marta")
	runner.check("C2-C8-C10-C22-notices-problems-people", dialog._notice_stack.visible
		and dialog._notice_stack.get_global_rect().end.y <= page.get_global_rect().position.y
		and header.get_global_rect().position.y < person.get_global_rect().position.y
		and page._rows.size() == 4 and page._open_key == "problem:blocked"
		and dialog.pages[0].value == "3, 1 problem" and dialog.pages[0].warn
		and header.get_node("Line").text == data.problems[0].line
		and header.get_node("Icon").modulate == dialog.colours.warn)
	runner.check("C11-C12-F2-problem-detail", page._detail.get_node("text").text == data.problems[0].text
		and page._detail.get_node("advice").text == data.problems[0].advice
		and not page._detail.get_node("outcome").visible)
	var details := _action(page, "report")
	runner.check("details-aligned-right", absf(details.get_global_rect().end.x
		- page._detail.get_node("Actions").get_global_rect().end.x) <= 1.0)
	details.grab_focus()
	await runner.process_frame
	dialog.accept()
	for frame in 3:
		await runner.process_frame
	runner.check("C13-report-subpage", report_calls == ["blocked"] and page.report_view.visible
		and dialog.heading.text == dialog.text("players.report") and not page.is_visible_in_tree()
		and dialog._back.has_focus() and not page._report_text.editable)
	page._report_text.select(0, 0, 0, 7)
	runner.check("C13-report-selectable", page._report_text.get_selected_text() == "English")
	# The headless display server always reports the mouse at (0,0), which
	# TextEdit uses for dragging. Set the selection during a held mouse press
	# to exercise the dialog's real release and pointer-focus path.
	page._report_text.deselect()
	var at: Vector2 = page._report_text.get_global_rect().position + Vector2(8, 12)
	await runner._click(at, func() -> void: page._report_text.select(0, 0, 0, 7))
	await runner.process_frame
	runner.check("C13-report-selection-survives-mouse-release", page._report_text.has_selection() and page._report_text.has_focus())
	dialog.set_pointer(false)
	dialog._back.grab_focus()
	dialog.scroll(1)
	runner.check("C13-report-scroll", page._report_text.scroll_vertical > 0)
	page._report_copy.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check("C14-copy-report-command", sent.back() == {"name": "copy_report", "args": {"id": "blocked"}})
	dialog.copied(false)
	runner.check("C14-copy-report-failed", page._report_feedback.visible and page._report_feedback.text == dialog.text("copied.x"))
	await runner.process_frame
	dialog.accept()
	dialog.copied(true)
	runner.check("C14-copy-report-ok", page._report_feedback.visible and page._report_feedback.text == dialog.text("copied.ok"))
	dialog.cancel()
	for frame in 3:
		await runner.process_frame
	runner.check("C13-back-restores-row", dialog.visible and page.report_id.is_empty()
		and page._open_key == "problem:blocked" and details.has_focus() and page.is_visible_in_tree())
	var solved: Dictionary = runner.example("players-solved").value
	dialog.update("players", solved)
	for frame in 3:
		await runner.process_frame
	runner.check("C9-C10-C16-recovered-row", page._open_key == "problem:blocked" and page._earlier_open
		and _header(page, "problem:blocked") == header and details.has_focus()
		and header.get_node("Icon").texture == dialog.icon_texture("ok")
		and page._detail.get_node("outcome").text == solved.solved[0].outcome
		and page._dropped.visible and page._dropped.text.contains("2"))
	page._earlier.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check("C16-solved-folds", not page._earlier_open and not header.is_visible_in_tree() and page._open_key.is_empty())
	await runner.process_frame
	dialog.accept()
	runner.check("C16-solved-unfolds", page._earlier_open and header.is_visible_in_tree())
	await runner.process_frame
	dialog.accept()
	var next: Dictionary = runner.example("players-problem").value
	next.problems[0].id = "next"
	dialog.update("players", next)
	var next_header := _header(page, "problem:next")
	var settled := next.problems.pop_back() as Dictionary
	next.solved.append(settled)
	dialog.update("players", next)
	runner.check("C9-unselected-recovered-row-folds", not next_header.is_visible_in_tree() and not page._earlier_open)
	dialog.update("players", runner.example("players-empty").value)
	runner.check("C20-cleared-on-new-snapshot", page._rows.is_empty() and page._intro.visible)
	dialog.close()
	await runner.process_frame


func _frames(count: int = 8) -> void:
	for frame in count:
		await runner.process_frame


func _many_people() -> Dictionary:
	var data: Dictionary = runner.example("players-problem").value
	for i in 30:
		var person: Dictionary = data.people[0].duplicate(true)
		person.id = "extra%d" % i
		data.people.append(person)
	return data


func _report_live_update(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var data := _many_people()
	dialog.update("players", data)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	var details := _action(page, "report")
	details.grab_focus()
	await _frames()
	dialog._notice_scroll.scroll_vertical = 40
	await _frames()
	var offset: int = dialog._notice_scroll.scroll_vertical
	dialog.accept()
	await _frames()
	dialog.cancel()
	await _frames()
	runner.check("report-back-restores-old-offset", offset > 0 and dialog._notice_scroll.scroll_vertical == offset
		and details.has_focus())
	dialog.accept()
	await _frames()
	data.solved.append(data.problems.pop_back())
	dialog.update("players", data)
	await _frames()
	dialog.cancel()
	await _frames()
	runner.check("report-back-reveals-moved-details", details.has_focus()
		and dialog._notice_scroll.get_global_rect().encloses(details.get_global_rect()))
	dialog.close()
	await runner.process_frame


func _pointer_open(parent: Control) -> void:
	for tall in [false, true]:
		var dialog: Variant = runner._new_dialog(parent)
		var data := _many_people()
		if tall:
			data.problems[0].text = "Connection problem\n".repeat(26)
		dialog.update("players", data)
		dialog.update("textures", runner.example("textures-ready").value)
		dialog.open()
		dialog.set_pointer(true)
		await _frames()
		var page: Variant = dialog._players
		var leo := _header(page, "person:leo")
		var view: Rect2 = dialog._notice_scroll.get_global_rect()
		var top := view.end.y - leo.size.y if tall else view.position.y + 20.0
		dialog._notice_scroll.scroll_vertical = roundi(leo.get_global_rect().position.y - top)
		await _frames()
		var offset: int = dialog._notice_scroll.scroll_vertical
		data.people[0].line = "Updated"
		dialog.update("players", data)
		await _frames()
		runner.check("players-pointer-update-keeps-offset-%s" % tall, offset > 0
			and dialog._notice_scroll.scroll_vertical == offset)
		await runner._click(leo.get_global_rect().get_center())
		await _frames()
		runner.check("players-pointer-open-reveals-card-%s" % tall, page._open_key == "person:leo"
			and view.encloses(leo.get_global_rect()) and view.has_point(page._detail.get_global_rect().position))
		dialog.close()
		await runner.process_frame


func _notice_timer(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.update("players", runner.example("players-playing").value)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	await runner._click(_header(page, "person:leo").get_global_rect().get_center())
	await _frames()
	var clock: Label = page._clocks[0].label
	var notices := [{"id": "long", "tone": "info", "title": "Notice",
		"text": "Status information\n".repeat(40), "actions": []}]
	runner.check("players-notice-timer-starts-visible", not page._timer.is_stopped())
	dialog.update("notices", notices)
	await _frames()
	runner.check("players-notice-timer-stops-offscreen", page._timer.is_stopped()
		and not dialog._notice_scroll.get_global_rect().intersects(page._detail.get_global_rect()))
	dialog._notice_scroll.scroll_vertical = 5
	await _frames()
	dialog._notice_scroll.scroll_vertical = 0
	await _frames()
	dialog.update("notices", [])
	await _frames()
	var before := clock.text
	await runner.create_timer(1.4).timeout
	runner.check("players-notice-timer-restarts-visible", not page._timer.is_stopped() and clock.text != before
		and dialog._notice_scroll.get_global_rect().intersects(page._detail.get_global_rect()))
	dialog.close()
	await runner.process_frame


func _copy_feedback(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	dialog.update("players", runner.example("players-problem").value)
	dialog.update("textures", runner.example("textures-ready").value)
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	_action(page, "report").grab_focus()
	dialog.accept()
	await _frames()
	page._report_copy.grab_focus()
	dialog.accept()
	await runner.process_frame
	dialog._copy.grab_focus()
	dialog.accept()
	dialog.copied(false)
	runner.check("copy-feedback-fifo-report-failure", sent.slice(-2) == ["copy_report", "copy"]
		and page._report_feedback.visible and page._report_feedback.text == dialog.text("copied.x")
		and dialog._copy_result.is_empty())
	dialog.copied(true)
	runner.check("copy-feedback-fifo-address-success", dialog._copy_result == "ok"
		and page._report_feedback.text == dialog.text("copied.x"))
	dialog.command.connect(func(name: String, _args: Dictionary) -> void:
		if name in ["copy", "copy_report"]:
			dialog.copied(name == "copy_report"))
	await runner.process_frame
	page._report_copy.grab_focus()
	dialog.accept()
	runner.check("copy-feedback-inline-report", page._report_feedback.visible
		and page._report_feedback.text == dialog.text("copied.ok"))
	await runner.process_frame
	dialog._copy.grab_focus()
	dialog.accept()
	runner.check("copy-feedback-inline-address", dialog._copy_result == "x"
		and page._report_feedback.text == dialog.text("copied.ok"))
	var code: Dictionary = runner.example("code-ready").value
	code.address = "http://192.168.1.23:8080"
	dialog.update("code", code)
	await runner.create_timer(1.8).timeout
	runner.check("copy-feedback-report-expires-after-address-change", not page._report_feedback.visible)
	dialog.close()
	await runner.process_frame


func _copy_feedback_content(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var data: Dictionary = runner.example("players-problem").value
	var other: Dictionary = data.problems[0].duplicate(true)
	other.id = "other"
	data.problems.append(other)
	dialog.update("players", data)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	_action(page, "report").grab_focus()
	dialog.accept()
	await _frames()
	page._report_copy.grab_focus()
	dialog.accept()
	await _frames()
	dialog.cancel()
	await _frames()
	_header(page, "problem:other").grab_focus()
	dialog.accept()
	await _frames()
	_action(page, "report").grab_focus()
	dialog.accept()
	await _frames()
	dialog.copied(true)
	runner.check("copy-feedback-late-report-ignored", page.report_id == "other" and not page._report_feedback.visible)
	page._report_copy.grab_focus()
	dialog.accept()
	dialog.copied(true)
	runner.check("copy-feedback-current-report-shown", page._report_feedback.visible
		and page._report_feedback.text == dialog.text("copied.ok"))
	await _frames()
	page._report_copy.grab_focus()
	dialog.accept()
	await _frames()
	dialog.cancel()
	await _frames()
	_action(page, "report").grab_focus()
	dialog.accept()
	await _frames()
	dialog.copied(false)
	runner.check("copy-feedback-reopened-report-ignored", page.report_id == "other" and not page._report_feedback.visible)
	dialog._copy.grab_focus()
	dialog.accept()
	var code: Dictionary = runner.example("code-ready").value
	code.address = "http://192.168.1.23:14452/"
	code.copy = code.address
	dialog.update("code", code)
	dialog.copied(true)
	runner.check("copy-feedback-late-address-ignored", dialog._copy_result.is_empty())
	await _frames()
	dialog._copy.grab_focus()
	dialog.accept()
	dialog.copied(true)
	runner.check("copy-feedback-current-address-shown", dialog._copy_result == "ok")
	await _frames()
	dialog._copy.grab_focus()
	dialog.accept()
	code.copy += "extra"
	dialog.update("code", code)
	dialog.copied(false)
	runner.check("copy-feedback-late-payload-ignored", dialog._copy_result.is_empty())
	dialog.close()
	await runner.process_frame


func _report_withdrawn(parent: Control) -> void:
	for remove in [false, true]:
		var dialog: Variant = runner._new_dialog(parent, {"report": func(_id: String) -> String: return "Report to read"})
		var data: Dictionary = runner.example("players-problem").value
		var sent: Array[String] = []
		dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
		dialog.update("players", data)
		dialog.update("textures", runner.example("textures-ready").value)
		dialog.open()
		await _frames()
		var page: Variant = dialog._players
		_action(page, "report").grab_focus()
		dialog.accept()
		await _frames()
		page._report_copy.grab_focus()
		await _frames()
		var original := data.duplicate(true)
		if remove:
			data.problems.clear()
		else:
			data.problems[0].report = false
		dialog.update("players", data)
		await _frames()
		runner.check("report-withdrawn-keeps-text-and-back-%s" % remove, page.report_view.visible
			and page._report_text.text == "Report to read" and not page._report_copy.visible and dialog._back.has_focus())
		dialog.update("players", original)
		await _frames()
		runner.check("report-restored-shows-copy-%s" % remove, page._report_copy.visible)
		page._report_copy.grab_focus()
		await _frames()
		original.solved.append(original.problems.pop_back())
		dialog.update("players", original)
		await _frames()
		runner.check("report-solved-keeps-copy-focus-%s" % remove, page._report_copy.visible and page._report_copy.has_focus())
		if remove:
			original.solved.clear()
		else:
			original.solved[0].report = false
		dialog.update("players", original)
		await _frames()
		dialog.accept()
		runner.check("report-withdrawn-accept-inert-%s" % remove, not "copy_report" in sent)
		dialog.close()
		await runner.process_frame

	var dialog: Variant = runner._new_dialog(parent)
	var data: Dictionary = runner.example("players-problem").value
	var sent: Array[String] = []
	dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
	dialog.update("players", data)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	_action(page, "report").grab_focus()
	dialog.accept()
	await _frames()
	data.problems[0].report = false
	await runner._click(page._report_copy.get_global_rect().get_center(), func() -> void:
		dialog.update("players", data))
	await _frames()
	runner.check("report-withdrawn-voids-held-copy", not "copy_report" in sent and not page._report_copy.visible)
	dialog.close()
	await runner.process_frame


func _device_timer_rows(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var data: Dictionary = runner.example("players-playing").value
	var counting: Dictionary = data.people[1].devices[0].duplicate(true)
	data.people[1].devices.clear()
	for i in 14:
		var device: Dictionary = counting.duplicate(true)
		device.id = str(i)
		device.step = device.steps
		data.people[1].devices.append(device)
	data.people[1].devices.append(counting)
	dialog.update("players", data)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	await runner._click(_header(page, "person:leo").get_global_rect().get_center())
	await _frames()
	dialog._notice_scroll.scroll_vertical = 0
	await _frames()
	var clock: Label = page._clocks[0].label
	var view: Rect2 = dialog._notice_scroll.get_global_rect()
	runner.check("players-device-timer-stops-when-counting-row-outside", page._timer.is_stopped()
		and not view.intersects(clock.get_global_rect()))
	dialog._notice_scroll.ensure_control_visible(clock)
	await _frames()
	var before := clock.text
	await runner.create_timer(1.4).timeout
	runner.check("players-device-timer-starts-when-counting-row-visible", not page._timer.is_stopped()
		and view.intersects(clock.get_global_rect()) and clock.text != before)
	dialog._notice_scroll.scroll_vertical = 0
	await _frames()
	runner.check("players-device-timer-stops-on-scroll-away", page._timer.is_stopped())
	dialog.close()
	await runner.process_frame


func _tones(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var data: Dictionary = runner.example("players-problem").value
	data.people = []
	data.solved = [data.problems[0].duplicate(true)]
	data.solved[0].id = "settled"
	dialog.update("players", data)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	await runner.process_frame
	var page: Variant = dialog._players
	page._earlier.grab_focus()
	dialog.accept()
	var tones := {"warn": ["bang", "warn"], "error": ["x", "danger"],
		"ok": ["ok", "good"], "ended": ["square", "muted"], "info": ["bang", "muted"]}
	for tone in tones:
		data.problems[0].tone = tone
		data.solved[0].tone = tone
		dialog.update("players", data)
		for frame in 3:
			await runner.process_frame
		var open_icon := _header(page, "problem:blocked").get_node("Icon") as TextureRect
		var solved_icon := _header(page, "problem:settled").get_node("Icon") as TextureRect
		var texture: Texture2D = dialog.icon_texture(tones[tone][0])
		var colour: Color = dialog.colours[tones[tone][1]]
		runner.check("C8-tone-" + tone, texture != null and open_icon.texture == texture
			and solved_icon.texture == texture and open_icon.modulate == colour and solved_icon.modulate == colour)
	dialog.close()
	await runner.process_frame


func _factory(form: int, _role: String, caption: String) -> Variant:
	var button := Button.new()
	button.text = caption
	button.action_mode = BaseButton.ACTION_MODE_BUTTON_RELEASE
	if form == 1:
		return button
	return {"control": button, "on_pressed": func(handler: Callable) -> void: button.pressed.connect(handler),
		"set_state": func(state: Dictionary) -> void:
			button.text = state.text
			button.disabled = state.disabled or state.busy}


func _actions(parent: Control, own_input: bool, supplied: int) -> void:
	var options := {"own_input": own_input}
	if supplied > 0:
		options["make_button"] = func(role: String, caption: String) -> Variant: return _factory(supplied, role, caption)
	var dialog: Variant = runner._new_dialog(parent, options)
	var sent: Array[Dictionary] = []
	dialog.command.connect(func(name: String, args: Dictionary) -> void: sent.append({"name": name, "args": args}))
	dialog.update("players", runner.example("players-problem").value)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.open()
	for frame in 3:
		await runner.process_frame
	var page: Variant = dialog.get("_players")
	var prefix := "F2-F5-%s-%d-" % [own_input, supplied]
	var open_header := _header(page, "problem:blocked")
	await runner._click(open_header.get_global_rect().get_center())
	runner.check(prefix + "mouse-closes-row-once", page._open_key.is_empty())
	await runner.process_frame
	await runner._click(open_header.get_global_rect().get_center())
	runner.check(prefix + "mouse-opens-row-once", page._open_key == "problem:blocked"
		and _header(page, "problem:blocked") == open_header)
	await runner.process_frame
	var action := _action(page, "action:allow")
	await runner._click(action.get_global_rect().get_center())
	runner.check(prefix + "mouse-once", sent.size() == 2 and sent.back() == {"name": "problem_action", "args": {"id": "blocked", "action": "allow"}})
	await runner.process_frame
	var busy: Dictionary = runner.example("players-busy").value
	busy.problems[0].actions[0].text = "Waiting for Windows…"
	await runner._click(action.get_global_rect().get_center(), func() -> void: dialog.update("players", busy))
	runner.check(prefix + "busy-in-flight-inert", sent.size() == 2 and _action(page, "action:allow") == action
		and not dialog._button_part(action).enabled())
	var error: Dictionary = runner.example("players-error").value
	error.problems[0].outcome = "Refused."
	dialog.update("players", error)
	for frame in 3:
		await runner.process_frame
	runner.check(prefix + "outcome-retry", _action(page, "action:allow") == action
		and dialog._button_part(action).enabled() and page._detail.get_node("outcome").text == "Refused.")
	dialog.set_pointer(false)
	action.grab_focus()
	await runner.process_frame
	dialog.update("players", busy)
	runner.check(prefix + "busy-focus-repairs", _header(page, "problem:blocked").has_focus())
	dialog.update("players", error)
	action.grab_focus()
	await runner.process_frame
	dialog.accept()
	runner.check(prefix + "accept-once", sent.size() == 3)
	var dismiss := _action(page, "dismiss")
	await runner.process_frame
	await runner._click(dismiss.get_global_rect().get_center())
	runner.check(prefix + "C15-dismiss-command-only", sent.size() == 4 and sent.back() == {"name": "dismiss", "args": {"id": "blocked"}}
		and page._rows.has("problem:blocked"))
	dialog.update("players", runner.example("players-playing").value)
	runner.check(prefix + "C15-mod-removes-problem", not page._rows.has("problem:blocked"))
	dialog.close()
	await runner.process_frame


func _visible_headers_ready(dialog: Variant) -> bool:
	var viewport: Rect2 = dialog._notice_scroll.get_global_rect()
	var count := 0
	for header in dialog._players._rows.values():
		if header.is_visible_in_tree() and viewport.intersects(header.get_global_rect()):
			count += 1
			if not header.has_node("Title") or not header.has_node("Icon"):
				return false
	return count > 0


func _populated_count(page: Variant) -> int:
	var count := 0
	for header in page._rows.values():
		if header.has_node("Title"):
			count += 1
	return count


func _large(parent: Control) -> void:
	var data: Dictionary = runner.example("players-problem").value
	var person: Dictionary = data.people[0]
	var problem: Dictionary = data.problems[0]
	data.people = []
	data.problems = []
	for i in 98:
		var item := person.duplicate(true)
		item.id = str(i)
		item.name = "Player %d" % i
		data.people.append(item)
	for i in 128:
		var item := problem.duplicate(true)
		item.id = str(i)
		data.problems.append(item)
	data.people[97].devices[0].step = 3
	var dialog: Variant = runner._new_dialog(parent)
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.update("players", data)
	var timing := OS.get_environment("HOST_UI_TIMING") == "1"
	var start := Time.get_ticks_usec() if timing else 0
	dialog.open()
	var open_ms := (Time.get_ticks_usec() - start) / 1000.0 if timing else 0.0
	var page: Variant = dialog._players
	runner.check("large-rail-and-rows-immediate", page._rows.size() == 226 and dialog.pages[0].value == "98, 128 problems")
	var max_frame_ms := 0.0
	var initial_range := 0.0
	for frame in 3:
		await runner.process_frame
		if timing:
			max_frame_ms = maxf(max_frame_ms, (Time.get_ticks_usec() - start) / 1000.0)
			start = Time.get_ticks_usec()
		if frame == 0:
			runner.check("large-first-frame-visible-headers", _visible_headers_ready(dialog))
			initial_range = dialog._notice_scroll.get_v_scroll_bar().max_value
	runner.check("large-stable-range-and-lazy-decoration", initial_range > 10000
		and dialog._notice_scroll.get_v_scroll_bar().max_value == initial_range
		and _populated_count(page) < 40)
	var first := _header(page, "problem:0")
	var last := _header(page, "person:97")
	first.grab_focus()
	await runner.process_frame
	runner._tap_key(KEY_UP)
	runner._tap_key(KEY_UP)
	await runner.process_frame
	runner.check("large-keyboard-last-row-before-decoration", last.has_focus() and last.has_node("Title")
		and _visible_headers_ready(dialog))
	runner._tap_pad(JOY_BUTTON_DPAD_UP)
	await runner.process_frame
	runner.check("large-gamepad-previous-row", _header(page, "person:96").has_focus())
	runner._tap_pad(JOY_BUTTON_DPAD_DOWN)
	await runner.process_frame
	runner.check("large-gamepad-last-row", last.has_focus() and _visible_headers_ready(dialog))
	dialog.setup({"own_input": false})
	first.grab_focus()
	await runner.process_frame
	runner._tap_key(KEY_UP)
	runner._tap_key(KEY_UP)
	await runner.process_frame
	runner.check("large-native-keyboard-last-row", last.has_focus() and _visible_headers_ready(dialog))
	dialog.setup({"own_input": true})
	var header := _header(page, "problem:64")
	header.grab_focus()
	await runner.process_frame
	dialog.accept()
	for frame in 3:
		await runner.process_frame
	var details := _action(page, "report")
	details.grab_focus()
	await runner.process_frame
	var offset: int = dialog._notice_scroll.scroll_vertical
	data.people[20].line = "Updated while reading"
	var update_start := Time.get_ticks_usec() if timing else 0
	dialog.update("players", data)
	var update_ms := (Time.get_ticks_usec() - update_start) / 1000.0 if timing else 0.0
	var update_frame_ms := 0.0
	for frame in 3:
		await runner.process_frame
		if timing:
			update_frame_ms = maxf(update_frame_ms, (Time.get_ticks_usec() - update_start) / 1000.0)
			update_start = Time.get_ticks_usec()
	runner.check("C17-large-update-retains-open-scroll-focus", page._open_key == "problem:64" and details.has_focus()
		and _action(page, "report") == details and dialog._notice_scroll.scroll_vertical == offset and offset > 0)
	dialog.setup({"language": "en-US"})
	for frame in 3:
		await runner.process_frame
	runner.check("large-language-change-keeps-state", page._row_language == "en-US" and page._open_key == "problem:64"
		and details.has_focus() and dialog._notice_scroll.scroll_vertical == offset and _visible_headers_ready(dialog)
		and not _header(page, "person:0").has_node("Title"))
	var max_scroll_ms := 0.0
	var all_scroll_frames_ready := true
	for i in 6:
		start = Time.get_ticks_usec() if timing else 0
		dialog.scroll(1)
		await runner.process_frame
		if timing:
			max_scroll_ms = maxf(max_scroll_ms, (Time.get_ticks_usec() - start) / 1000.0)
		all_scroll_frames_ready = all_scroll_frames_ready and _visible_headers_ready(dialog)
	runner.check("large-list-scrolls", dialog._notice_scroll.scroll_vertical > offset and all_scroll_frames_ready
		and dialog._notice_scroll.get_v_scroll_bar().max_value == initial_range)
	if timing:
		print("PLAYERS timing ms: open=", open_ms, " open frame=", max_frame_ms, " update=", update_ms, " update frame=", update_frame_ms, " max scroll frame=", max_scroll_ms)
		runner.check("large-list-no-pause-over-50-ms", maxf(max_frame_ms, maxf(update_frame_ms, max_scroll_ms)) < 50.0)
	last.grab_focus()
	await runner.process_frame
	dialog.accept()
	for frame in 3:
		await runner.process_frame
	dialog._notice_scroll.ensure_control_visible(page._detail)
	for frame in 3:
		await runner.process_frame
	runner.check("C6-timer-on-visible-device", not page._timer.is_stopped())
	dialog.scroll(-2)
	for frame in 3:
		await runner.process_frame
	runner.check("C6-timer-off-scrolled-away-device", page._timer.is_stopped())
	dialog.close()
	await runner.process_frame

	await _bulk_update(parent, data, timing)


func _bulk_update(parent: Control, data: Dictionary, timing: bool) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var small: Dictionary = data.duplicate(true)
	small.problems = small.problems.slice(0, 20)
	small.people = []
	dialog.update("textures", runner.example("textures-ready").value)
	dialog.update("players", small)
	dialog.open()
	for frame in 3:
		await runner.process_frame
	var page: Variant = dialog._players
	var header := _header(page, "problem:15")
	header.grab_focus()
	await runner.process_frame
	dialog.accept()
	for frame in 3:
		await runner.process_frame
	var details := _action(page, "report")
	details.grab_focus()
	await runner.process_frame
	var offset: int = dialog._notice_scroll.scroll_vertical
	var start := Time.get_ticks_usec()
	dialog.update("players", data)
	var update_ms := (Time.get_ticks_usec() - start) / 1000.0
	runner.check("bulk-update-rail-and-rows-immediate", page._rows.size() == 226
		and dialog.pages[0].value == "98, 128 problems")
	var max_frame_ms := 0.0
	var range_after := 0.0
	for frame in 3:
		await runner.process_frame
		max_frame_ms = maxf(max_frame_ms, (Time.get_ticks_usec() - start) / 1000.0)
		start = Time.get_ticks_usec()
		if frame == 0:
			runner.check("bulk-update-first-frame-visible", _visible_headers_ready(dialog))
			range_after = dialog._notice_scroll.get_v_scroll_bar().max_value
	runner.check("bulk-update-stable-position", details.has_focus() and page._open_key == "problem:15"
		and _action(page, "report") == details and dialog._notice_scroll.scroll_vertical == offset and offset > 0
		and range_after == dialog._notice_scroll.get_v_scroll_bar().max_value and _populated_count(page) < 40)
	if timing:
		print("PLAYERS bulk timing ms: update=", update_ms, " frame=", max_frame_ms)
		runner.check("bulk-update-no-pause-over-50-ms", max_frame_ms < 50.0)
	dialog.close()
	await runner.process_frame
	dialog = runner._new_dialog(parent)
	dialog.update("players", data)
	dialog.open()
	page = dialog._players
	runner.check("close-before-first-decoration", _populated_count(page) < 40)
	dialog.close()
	for frame in 3:
		await runner.process_frame
	runner.check("large-close-cancels-decoration", not is_instance_valid(dialog) and not is_instance_valid(page))


func _report_navigation_update(parent: Control) -> void:
	var dialog: Variant = runner._new_dialog(parent)
	var data := _many_people()
	dialog.update("players", data)
	dialog.open()
	await _frames()
	var page: Variant = dialog._players
	var details := _action(page, "report")
	details.grab_focus()
	await _frames()
	dialog._notice_scroll.scroll_vertical = 40
	await _frames()
	var offset: int = dialog._notice_scroll.scroll_vertical
	dialog.accept()
	data.people[0].line += "?"
	dialog.update("players", data)
	await _frames()
	runner.check("report-open-update-scroll-top", dialog._report_open() and dialog._notice_scroll.scroll_vertical == 0)
	dialog.cancel()
	data.people[0].line += "?"
	dialog.update("players", data)
	await _frames()
	runner.check("report-back-update-scroll", offset > 0 and dialog._notice_scroll.scroll_vertical == offset and details.has_focus())
	for id in ["mods", "textures"]:
		dialog.accept()
		await _frames()
		var rail_entry: Control = dialog._rail_entries[id]
		rail_entry.grab_focus()
		await _frames()
		dialog.accept()
		await _frames()
		runner.check("report-rail-keeps-focus-" + id, dialog.selected_page == id and rail_entry.has_focus())
		if rail_entry.has_focus():
			dialog.accept()
			await _frames()
			runner.check("report-rail-second-accept-" + id, is_instance_valid(dialog) and dialog.visible)
		else:
			runner.check("report-rail-second-accept-" + id, false)
		dialog._choose_page("players")
		details.grab_focus()
		await _frames()
	dialog.close()
	await runner.process_frame


func _problem_changed_action(parent: Control) -> void:
	for own_input in [false, true]:
		var dialog: Variant = runner._new_dialog(parent, {"own_input": own_input, "make_button": runner._binding_factory(false)})
		var sent: Array[String] = []
		dialog.command.connect(func(name: String, _args: Dictionary) -> void: sent.append(name))
		var data: Dictionary = runner.example("players-problem").value
		dialog.update("players", data)
		dialog.open()
		dialog.set_pointer(true)
		await _frames()
		var page: Variant = dialog._players
		var action := _action(page, "action:allow")
		await runner._click(action.get_global_rect().get_center(), func() -> void:
			data.problems[0].actions[0].text = "Try again"
			dialog.update("players", data))
		runner.check("problem-changed-caption-voids-press-%s" % own_input, not "problem_action" in sent)
		await _frames()
		action = _action(page, "action:allow")
		var count := sent.count("problem_action")
		await runner._click(action.get_global_rect().get_center(), func() -> void:
			data.people[0].line += "?"
			dialog.update("players", data))
		runner.check("problem-unchanged-action-keeps-press-%s" % own_input, sent.count("problem_action") == count + 1 and _action(page, "action:allow") == action)
		await _frames()
		count = sent.count("problem_action")
		await runner._click(action.get_global_rect().get_center(), func() -> void:
			data.problems[0].actions[0].busy = true
			dialog.update("players", data)
			data.problems[0].actions[0].busy = false
			dialog.update("players", data))
		runner.check("problem-busy-cycle-voids-press-%s" % own_input, sent.count("problem_action") == count)
		await _frames()
		await runner._click(_action(page, "action:allow").get_global_rect().get_center())
		runner.check("problem-busy-cycle-fresh-press-%s" % own_input, sent.count("problem_action") == count + 1)
		page._show_report("blocked")
		await _frames()
		await runner._click(page._report_copy.get_global_rect().get_center(), func() -> void:
			page.hide_report()
			page._show_report("blocked"))
		runner.check("report-reopening-voids-held-copy-%s" % own_input, not "copy_report" in sent)
		await _frames()
		await runner._click(page._report_copy.get_global_rect().get_center())
		runner.check("report-reopened-fresh-copy-%s" % own_input, sent.count("copy_report") == 1)
		dialog.close()
		await runner.process_frame

func _held_binding_updates(parent: Control) -> void:
	for own_input in [false, true]:
		for pad in [false, true]:
			var dialog: Variant = runner._new_dialog(parent, {"own_input": own_input, "make_button": runner._binding_factory(false)})
			var sent: Array[Dictionary] = []
			dialog.command.connect(func(name: String, args: Dictionary) -> void: sent.append({"name": name, "args": args}))
			var data: Dictionary = runner.example("players-problem").value
			var other: Dictionary = data.problems[0].duplicate(true)
			other.id = "other"
			data.problems.append(other)
			dialog.update("players", data)
			dialog.open()
			await _frames()
			var page: Variant = dialog._players
			var prefix := "held-binding-%s-%s-" % [own_input, pad]
			var action := _action(page, "action:allow")
			action.grab_focus()
			var count := sent.size()
			runner.root.push_input(runner._binding_input(pad, true))
			await _frames()
			data.problems[0].actions[0].busy = true
			dialog.update("players", data)
			await _frames()
			data.problems[0].actions[0].busy = false
			data.problems[0].actions[0].text = "Try again"
			dialog.update("players", data)
			await _frames()
			_action(page, "action:allow").grab_focus()
			runner.root.push_input(runner._binding_input(pad, false))
			runner.check(prefix + "busy-cycle-voids-release", sent.size() == count)
			count = sent.size()
			await _frames()
			runner.root.push_input(runner._binding_input(pad, true))
			await _frames()
			runner.root.push_input(runner._binding_input(pad, false))
			runner.check(prefix + "fresh-action", sent.size() == count + 1
				and sent.back() == {"name": "problem_action", "args": {"id": "blocked", "action": "allow"}})
			page._show_report("blocked")
			await _frames()
			page._report_copy.grab_focus()
			count = sent.size()
			runner.root.push_input(runner._binding_input(pad, true))
			await _frames()
			page.hide_report()
			await _frames()
			page._show_report("other")
			await _frames()
			page._report_copy.grab_focus()
			runner.root.push_input(runner._binding_input(pad, false))
			runner.check(prefix + "report-opening-voids-release", sent.size() == count)
			count = sent.size()
			await _frames()
			runner.root.push_input(runner._binding_input(pad, true))
			await _frames()
			runner.root.push_input(runner._binding_input(pad, false))
			dialog.copied(true)
			runner.check(prefix + "fresh-report-feedback", sent.size() == count + 1
				and sent.back() == {"name": "copy_report", "args": {"id": "other"}}
				and page._report_feedback.visible and page._report_feedback.text == dialog.text("copied.ok"))
			dialog.close()
			await runner.process_frame


func _keyboard_pad_open_and_scroll(parent: Control) -> void:
	runner.root.size = Vector2i(1680, 1260)
	parent.size = Vector2(1680, 1260)
	for pad in [false, true]:
		var dialog: Variant = runner._new_dialog(parent)
		var data: Dictionary = runner.example("players-playing").value
		for i in 40:
			var person: Dictionary = data.people[1].duplicate(true)
			person.id = "extra%d" % i
			data.people.append(person)
		dialog.update("players", data)
		dialog.update("textures", runner.example("textures-ready").value)
		dialog.open()
		await _frames()
		var page: Variant = dialog._players
		var header := _header(page, "person:extra39")
		dialog._focus_target(header)
		await _frames()
		if pad:
			runner._tap_pad(JOY_BUTTON_A)
		else:
			runner._tap_key(KEY_ENTER)
		await _frames()
		var view: Rect2 = dialog._notice_scroll.get_global_rect()
		var device: Control = page._detail.get_child(0)
		runner.check("open-last-device-in-view-%s" % pad, header.has_focus()
			and page._open_key == "person:extra39" and view.encloses(header.get_global_rect())
			and view.encloses(device.get_global_rect()))
		# Page scrolling after a refresh must replace the pending scroll restore.
		var first := _header(page, "person:marta")
		dialog._focus_target(first)
		await _frames()
		dialog._notice_scroll.scroll_vertical = 0
		await _frames()
		for direction in [1, -1]:
			dialog._notice_scroll.scroll_vertical = 0 if direction == 1 else roundi(dialog._notice_scroll.get_v_scroll_bar().page)
			await _frames()
			var before: int = dialog._notice_scroll.scroll_vertical
			data.people[0].line += "?"
			dialog.update("players", data)
			if pad:
				runner._tap_pad(JOY_BUTTON_RIGHT_SHOULDER if direction == 1 else JOY_BUTTON_LEFT_SHOULDER)
			else:
				runner._tap_key(KEY_PAGEDOWN if direction == 1 else KEY_PAGEUP)
			var expected: int = maxi(0, before + direction * roundi(dialog._notice_scroll.get_v_scroll_bar().page))
			await _frames()
			runner.check("update-then-page-scroll-%s-%d" % [pad, direction],
				dialog._notice_scroll.scroll_vertical == expected and page._open_key == "person:extra39"
				and first.has_focus())
		dialog.close()
		await runner.process_frame
	runner.root.size = Vector2i(1920, 1080)
	parent.size = Vector2(1920, 1080)
