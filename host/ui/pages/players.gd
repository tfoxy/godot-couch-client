extends "page.gd"

const Sections := preload("../sections.gd")
## Players owns presentation state. The mod owns every person, problem and action.

enum HeaderAnchor { LEFT, STRETCH, RIGHT }


# A row's labels and icons supply all of its content. BaseButton provides
# native pointer and keyboard activation without a text or icon minimum size.
class HeaderButton extends BaseButton:
	var focus_style: StyleBox

	func _notification(what: int) -> void:
		if what == NOTIFICATION_FOCUS_ENTER or what == NOTIFICATION_FOCUS_EXIT:
			queue_redraw()

	func _draw() -> void:
		if has_focus() and focus_style != null:
			draw_style_box(focus_style, Rect2(Vector2.ZERO, size))


var report_id := ""
var report_opening := 0
var report_view: VBoxContainer
var _report_text: TextEdit
var _report_copy: Control
var _report_feedback: Label
var _report_feedback_timer: Timer
var _report_scroll := 0
var _report_return: Control
var _report_maker: Variant
var _rows: Dictionary = {}
var _open_key := ""
var _user_selected := false
var _earlier_open := false
var _earlier: Button
var _dropped: Label
var _intro: VBoxContainer
var _hint: VBoxContainer
var _unreached: Label
var _open_card: PanelContainer
var _open_body: VBoxContainer
var _open_header: HeaderButton
var _detail: VBoxContainer
var _detail_data: Dictionary = {}
var _detail_key := ""
var _detail_maker: Variant
var _detail_language := ""
var _timer: Timer
var _clocks: Array[Dictionary] = []
var _snapshot_at := 0
var _styled_unit := 0.0
var _styled_colours: Dictionary = {}
var _styled_font: Font
var _styled_language := ""
var _header_height := 80.0
var _row_language := ""
var _row_card: StyleBoxFlat
var _row_focus: StyleBoxFlat
var _headers_pending := false
var _header_accessible := false


func _init(host: Control) -> void:
	super(host)
	name = "PlayersContent"


func _ready() -> void:
	_timer = Timer.new()
	_timer.wait_time = 1.0
	_timer.timeout.connect(_tick)
	add_child(_timer)
	visibility_changed.connect(_sync_timer)
	visibility_changed.connect(_schedule_headers)
	dialog._notice_scroll.get_v_scroll_bar().value_changed.connect(_scroll_changed)
	resized.connect(_sync_timer)
	sort_children.connect(_schedule_headers)
	dialog._notice_scroll.sort_children.connect(_schedule_headers)
	dialog._page_stack.sort_children.connect(_schedule_headers)
	_intro = _stack(self, "Intro", ITEM_GAP)
	_unreached = dialog._wrap_label(self, "Unreached")
	_hint = VBoxContainer.new()
	_hint.name = "TextureHint"
	add_child(_hint)
	_earlier = Button.new()
	_header_accessible = "accessibility_name" in _earlier
	_earlier.name = "Earlier"
	_earlier.clip_text = true
	dialog._wire_button(_earlier, _toggle_earlier)
	add_child(_earlier)
	_dropped = dialog._wrap_label(self, "Dropped")
	_open_card = PanelContainer.new()
	_open_card.name = "Expanded"
	_open_card.hide()
	add_child(_open_card)
	_open_body = VBoxContainer.new()
	_open_card.add_child(_open_body)
	_detail = VBoxContainer.new()
	_detail.name = "Detail"
	_open_body.add_child(_detail)
	_detail.resized.connect(_sync_timer)
	_snapshot_at = Time.get_ticks_msec()
	_build_report()


func refresh(section: String = "") -> void:
	if not is_node_ready():
		return
	_sync_row_styles()
	if section == "players":
		_snapshot_at = Time.get_ticks_msec()
	var data: Dictionary = dialog.sections.values.get("players", {})
	var problems: Array = data.get("problems", [])
	var people: Array = data.get("people", [])
	var solved: Array = data.get("solved", [])
	var dropped: int = int(data.get("dropped", 0))
	var keys: Dictionary = {}
	var solved_keys: Dictionary = {}
	for problem in solved:
		solved_keys[_key("problem", problem)] = true
	for problem in problems + solved:
		keys[_key("problem", problem)] = true
	for person in people:
		keys[_key("person", person)] = true
	if _open_key not in keys:
		_open_key = ""
	if _open_key.is_empty() and not _user_selected and not problems.is_empty():
		_open_key = _key("problem", problems[0])
	for problem in solved:
		if _key("problem", problem) == _open_key:
			_earlier_open = true
			break
	if is_instance_valid(_open_header) and _open_header.get_meta("key") != _open_key:
		_close_card()
	# Keep the same header Controls when an item changes or moves. The focus and
	# an in-flight press belong to that item for its whole lifetime.
	var index := 1 # Intro follows the Timer.
	_intro.visible = problems.is_empty() and people.is_empty()
	if section.is_empty() or (_intro.visible and _intro.get_child_count() == 0):
		_build_intro()
	if section in ["", "players", "textures"]:
		_build_hint(_intro.visible)
	if section in ["", "players"]:
		_build_unreached(_intro.visible)
	for item in problems:
		index = _put_row("problem", item, index, false)
	for extra in [_unreached, _hint]:
		move_child(extra, index + 1)
		index += 1
	for item in people:
		index = _put_row("person", item, index, false)
	_earlier.visible = not solved.is_empty()
	_earlier.text = dialog.text("players.earlier", {"count": solved.size()}, solved.size())
	_earlier.icon = dialog.icon_texture("down" if _earlier_open else "next")
	dialog._accessible(_earlier, _earlier.text)
	move_child(_earlier, index + 1)
	index += 1
	if _earlier_open:
		for item in solved:
			index = _put_row("problem", item, index, true)
	for key in _rows.keys():
		var header: HeaderButton = _rows[key]
		if key not in keys:
			remove_child(header)
			header.queue_free()
			_rows.erase(key)
		elif not _earlier_open and key in solved_keys:
			header.hide()
	_dropped.visible = dropped > 0
	_dropped.text = dialog.text("players.dropped", {"count": dropped}, dropped)
	move_child(_dropped, get_child_count() - 1)
	_row_language = dialog.options.language
	_sync_detail(section)
	_sync_timer()
	# While the layout settles, a new line can be out of view for a moment, which stops the timer.
	if not _clocks.is_empty() and not get_tree().process_frame.is_connected(_sync_timer):
		get_tree().process_frame.connect(_sync_timer, CONNECT_ONE_SHOT)


func _key(kind: String, data: Dictionary) -> String:
	return kind + ":" + str(data.get("id", ""))


func _put_row(kind: String, data: Dictionary, index: int, solved: bool) -> int:
	var key := _key(kind, data)
	var header: HeaderButton = _rows.get(key)
	var fresh := header == null
	if fresh:
		header = HeaderButton.new()
		header.focus_style = _row_focus
		header.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		header.set_meta("key", key)
		header.set_meta("populated", false)
		header.custom_minimum_size.y = _header_height * dialog.unit
		dialog._wire_button(header, _toggle_row.bind(key))
		_rows[key] = header
		add_child(header)
	var open: bool = key == _open_key
	if open and header != _open_header:
		_open_header = header
		dialog._path_order.clear()
		remove_child(header)
		_open_body.add_child(header)
		_open_body.move_child(header, 0)
		_open_card.show()
	var slot: Control = _open_card if open else header
	slot.show()
	if slot.get_index() != index + 1:
		move_child(slot, index + 1)
	if not fresh and header.get_meta("data") == data and header.get_meta("solved") == solved \
			and header.get_meta("open") == open and _row_language == dialog.options.language:
		return index + 1
	header.set_meta("data", data)
	header.set_meta("solved", solved)
	header.set_meta("open", open)
	var title: String = data.get("title", "") if kind == "problem" else data.get("name", "")
	if kind == "person" and title.is_empty():
		title = dialog.text("players.choosing")
	var line: String = data.get("line", "")
	var icon: String = data.get("icon", "unknown")
	var colour := "warn" if data.get("warn", false) else "muted"
	if kind == "problem":
		var tone: String = data.get("tone", "info")
		icon = {"ok": "ok", "ended": "square", "error": "x"}.get(tone, "bang")
		colour = {"ok": "good", "error": "danger", "warn": "warn"}.get(tone, "muted")
	else:
		var devices: Array = data.get("devices", [])
		if devices.size() == 1:
			var device: Dictionary = devices[0]
			if _in_progress(device):
				line = dialog.text("players.stage", {"line": line, "progress": _progress(device)}) if not line.is_empty() else _progress(device)
	header.set_meta("title", title)
	header.set_meta("line", line)
	header.set_meta("icon", icon)
	header.set_meta("colour", colour)
	header.set_meta("line_colour", "muted" if kind == "problem" else colour)
	if _header_accessible:
		header.set("accessibility_name", title + "\n" + line)
	if header.get_meta("populated"):
		_sync_header(header)
		if _row_language != dialog.options.language:
			_style_header(header)
	return index + 1


func _close_card() -> void:
	dialog._path_order.clear()
	_open_body.remove_child(_open_header)
	add_child(_open_header)
	move_child(_open_header, _open_card.get_index())
	_open_header.set_meta("open", false)
	if _open_header.get_meta("populated"):
		_sync_header(_open_header)
	_open_header = null
	_open_card.hide()


# Every row has its final height and a real focusable header as soon as the
# snapshot arrives. Only the headers near the viewport need decorative nodes.
# Keeping those nodes out of the initial build also keeps the scroll range
# independent of the work done to display their captions and icons.
func _schedule_headers() -> void:
	if not _headers_pending:
		_headers_pending = true
		_sync_headers.call_deferred()


func _sync_headers() -> void:
	_headers_pending = false
	_sync_timer()
	if not is_node_ready() or not is_visible_in_tree():
		return
	var viewport: Rect2 = dialog._notice_scroll.get_global_rect()
	var near := viewport.grow(160 * dialog.unit)
	var far := viewport.grow(viewport.size.y)
	for header in _rows.values():
		if not header.is_visible_in_tree() or header.size.x <= 0:
			continue
		var rect: Rect2 = header.get_global_rect()
		if not header.get_meta("populated") and near.intersects(rect):
			_populate_header(header)
		elif header.get_meta("populated") and not far.intersects(rect):
			_clear(header)
			header.set_meta("populated", false)


func _populate_header(header: HeaderButton) -> void:
	dialog._add_icon(header, "Icon", "")
	dialog._add_label(header, "Title")
	dialog._add_label(header, "Line")
	dialog._add_icon(header, "Arrow", "")
	header.set_meta("populated", true)
	_sync_header(header)
	_style_header(header)


func _sync_header(header: HeaderButton) -> void:
	(header.get_node("Title") as Label).text = header.get_meta("title")
	(header.get_node("Line") as Label).text = header.get_meta("line")
	var icon := header.get_node("Icon") as TextureRect
	icon.texture = dialog.icon_texture(header.get_meta("icon"))
	icon.modulate = dialog.colours[header.get_meta("colour")]
	(header.get_node("Line") as Label).add_theme_color_override("font_color", dialog.colours[header.get_meta("line_colour")])
	(header.get_node("Arrow") as TextureRect).texture = dialog.icon_texture("down" if header.get_meta("open") else "next")


func _toggle_row(key: String) -> void:
	_user_selected = true
	_open_key = "" if _open_key == key else key
	dialog._refresh("player_view")
	dialog.retake_focus()
	if _open_key == key:
		_reveal_open_card.call_deferred(key)


func _reveal_open_card(key: String) -> void:
	# The collapsed card above this header can change both its position and
	# the scroll range. Wait until the containers publish their new geometry.
	await get_tree().process_frame
	if not is_visible_in_tree() or _open_key != key:
		return
	var scroll: ScrollContainer = dialog._notice_scroll
	var viewport := scroll.get_global_rect()
	var header := _open_header.get_global_rect()
	if not viewport.encloses(header) or not viewport.has_point(_detail.get_global_rect().position):
		scroll.scroll_vertical += floori(header.position.y - viewport.position.y)


func _toggle_earlier() -> void:
	_earlier_open = not _earlier_open
	if not _earlier_open and _rows.has(_open_key) and _rows[_open_key].get_meta("solved", false):
		_open_key = ""
		_user_selected = true
	dialog._refresh("player_view")
	dialog.retake_focus()


func _sync_detail(section: String) -> void:
	var header: HeaderButton = _rows.get(_open_key)
	if header == null or not _open_card.visible:
		_detail_key = ""
		_clocks.clear()
		return
	var data: Dictionary = header.get_meta("data")
	var same_item: bool = _detail_key == _open_key and _detail_maker == dialog.options.get("make_button")
	var same_language: bool = _detail_language == dialog.options.language
	if not same_item or not same_language or data != _detail_data or section == "players":
		if not same_item:
			_clear(_detail)
		_detail_key = _open_key
		_detail_data = data
		_detail_maker = dialog.options.get("make_button")
		_detail_language = dialog.options.language
		if _open_key.begins_with("person:"):
			_build_devices(data)
		else:
			_update_problem(data)


func _in_progress(device: Dictionary) -> bool:
	return int(device.get("steps", 0)) > 0 and int(device.get("step", 0)) < int(device.get("steps", 0))


func _progress(device: Dictionary) -> String:
	return dialog.text("players.progress", {"step": int(device.get("step", 0)), "steps": int(device.get("steps", 0))})


func _build_devices(person: Dictionary) -> void:
	_clear(_detail)
	_clocks.clear()
	for device in person.get("devices", []):
		var row := HBoxContainer.new()
		_detail.add_child(row)
		var icon: TextureRect = dialog._add_icon(row, "Icon", device.get("kind", "unknown"))
		icon.set_meta("size", 32)
		icon.set_meta("colour", "muted")
		var lines := _stack(row, "Lines", PAIR_GAP)
		_label(lines, "Device", device.get("label", ""), 26, "text", true)
		_label(lines, "Stage", device.get("line", ""), 24, "muted")
		if _in_progress(device):
			var timing := _label(lines, "Progress", "", 24, "muted")
			if device.has("since_s"):
				_clocks.append({"label": timing, "device": device})
			else:
				timing.text = _progress(device)
		elif int(device.get("steps", 0)) > 0:
			var check: TextureRect = dialog._add_icon(row, "Complete", "ok")
			check.set_meta("size", 30)
			check.set_meta("colour", "good")
	_tick()


func _update_problem(problem: Dictionary) -> void:
	_clocks.clear()
	for field in ["text", "advice", "outcome"]:
		var label := _detail.get_node_or_null(field) as Label
		if label == null:
			label = _label(_detail, field, "", 24, "text")
		label.text = problem.get(field, "")
		label.visible = not label.text.is_empty()
	var actions := _detail.get_node_or_null("Actions") as HFlowContainer
	if actions == null:
		actions = HFlowContainer.new()
		actions.name = "Actions"
		_detail.add_child(actions)
	var specs: Array[Dictionary] = []
	for action in problem.get("actions", []):
		specs.append({"key": "action:" + str(action.get("id", "")), "caption": action.get("text", ""),
			"role": "main" if action.get("main", false) else "quiet", "busy": action.get("busy", false),
			"handler": _emit_problem.bind("problem_action", problem.get("id", ""), action.get("id", ""))})
	if problem.get("dismiss", false):
		specs.append({"key": "dismiss", "caption": dialog.text("players.dismiss"), "role": "quiet", "busy": false,
			"handler": _emit_problem.bind("dismiss", problem.get("id", ""))})
	if problem.get("report", false):
		specs.append({"key": "report", "caption": dialog.text("players.details"), "role": "quiet", "style": "link", "busy": false,
			"handler": _show_report.bind(problem.get("id", ""))})
	var existing: Dictionary = {}
	for child in actions.get_children():
		existing[child.get_meta("key")] = child
	for i in specs.size():
		var spec: Dictionary = specs[i]
		var button: Control = existing.get(spec.key)
		var restore_focus := false
		var replace := false
		if button != null:
			var enabled: bool = dialog._button_part(button).enabled()
			var renamed: bool = enabled and not spec.busy and spec.key.begins_with("action:") \
				and button.get_meta("button_caption") != spec.caption
			# A supplied control may still deliver the release when a busy
			# action becomes available again during the same press.
			var reenabled: bool = not enabled and not spec.busy and (not dialog._held_mouse.is_empty() or not dialog._down.is_empty())
			replace = button.get_meta("button_role") != spec.role or renamed or reenabled
		if replace:
			restore_focus = button.has_focus()
			actions.remove_child(button)
			button.queue_free()
			button = null
		if button == null:
			button = dialog._action_button(actions, "Action", spec.role, spec.caption, spec.handler)
			button.set_meta("key", spec.key)
		button.set_meta("button_caption", spec.caption)
		button.set_meta("style", spec.get("style", spec.role))
		if spec.key == "report":
			button.size_flags_horizontal = Control.SIZE_EXPAND | Control.SIZE_SHRINK_END
		dialog._accessible(button, spec.caption)
		if spec.busy and button.has_focus():
			dialog._focus_target(_rows[_open_key])
		dialog._button_part(button).set_state(false, spec.busy, spec.caption)
		actions.move_child(button, i)
		if restore_focus and not spec.busy:
			dialog._focus_target(button)
		existing.erase(spec.key)
	for child in existing.values():
		actions.remove_child(child)
		child.queue_free()
	actions.visible = not specs.is_empty()


func _emit_problem(command: String, id: String, action: String = "") -> void:
	var args := {"id": id}
	if command == "problem_action":
		args["action"] = action
	dialog.command.emit(command, args)


func _scroll_changed(_value: float) -> void:
	_sync_timer.call_deferred()
	_schedule_headers()


func _sync_timer() -> void:
	if not is_instance_valid(_timer):
		return
	if is_visible_in_tree() and _detail.visible and report_id.is_empty():
		var viewport: Rect2 = dialog._notice_scroll.get_global_rect()
		for clock in _clocks:
			var label: Label = clock.label
			if label.is_visible_in_tree() and viewport.intersects(label.get_global_rect()):
				if _timer.is_stopped():
					_tick()
					_timer.start()
				return
	_timer.stop()


func _tick() -> void:
	var elapsed := (Time.get_ticks_msec() - _snapshot_at) / 1000.0
	for clock in _clocks:
		var device: Dictionary = clock.device
		var seconds := maxi(0, floori(float(device.get("since_s", 0.0)) + elapsed))
		var label: Label = clock.label
		label.text = dialog.text("players.stage", {"line": _progress(device),
			"progress": dialog.text("players.seconds", {"count": seconds}, seconds)})


func _build_intro() -> void:
	_clear(_intro)
	for i in range(1, 4):
		_numbered_step(_intro, i, dialog.text("players.step%d.title" % i),
			dialog.text("players.step%d.text" % i))


func _build_unreached(empty: bool) -> void:
	_unreached.visible = empty and dialog.sections.values.get("players", {}).get("unreached", false)
	_unreached.text = dialog.text("players.unreached", {"help": dialog.text("help")})


func _build_hint(empty: bool) -> void:
	var textures: Dictionary = dialog.sections.values.get("textures", {})
	var state: String = textures.get("state", "none")
	var phones := Sections.texture_devices(textures)
	_hint.visible = textures.get("available", false) and state != "ready" \
		and (empty or (not phones.is_empty() and state != "running"))
	if not _hint.visible:
		return
	var cancel := state in ["running", "cancelling"]
	# Replace a control if its command changes, so a held press cannot invoke
	# the newly available command. Other updates leave its identity intact.
	var action_caption: String = dialog.text("players.textures.cancel" if cancel else "players.textures.prepare" if empty else "players.textures.short")
	var spec := {"empty": empty, "cancel": cancel, "maker": dialog.options.get("make_button")}
	if _hint.get_meta("spec", {}) != spec:
		_clear(_hint)
		_hint.set_meta("spec", spec)
		var card := PanelContainer.new()
		card.name = "Card"
		card.set_meta("card", "warn-back")
		_hint.add_child(card)
		var body: BoxContainer = VBoxContainer.new() if empty else HBoxContainer.new()
		card.add_child(body)
		var title := HBoxContainer.new()
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body.add_child(title)
		var icon: TextureRect = dialog._add_icon(title, "Icon", "tex")
		icon.set_meta("size", 42)
		icon.set_meta("colour", "warn")
		var lines := _stack(title, "Lines", PAIR_GAP)
		_label(lines, "Title", "", 28, "text", true)
		_label(body if empty else lines, "Text", "", 24, "text")
		if cancel:
			_label(body if empty else lines, "State", "", 24, "text", true)
			_label(body if empty else lines, "Progress", "", 24, "text")
			var bar := ProgressBar.new()
			bar.name = "Bar"
			bar.show_percentage = false
			(body if empty else lines).add_child(bar)
		var actions: Container = HFlowContainer.new() if empty else HBoxContainer.new()
		if not empty:
			actions.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		body.add_child(actions)
		dialog._action_button(actions, "Prepare", "quiet" if cancel else "main", action_caption,
			_emit_texture.bind("cancel_textures" if cancel else "prepare_textures"))
		if empty:
			_label(actions, "Meanwhile", "", 24, "text")
	var card := _hint.get_node("Card")
	var caption: String = dialog.text("players.textures.title")
	if not empty:
		var newest: Dictionary = phones.back()
		var key := "players.textures.joined_tablet" if newest.get("kind") == "tablet" else "players.textures.joined"
		caption = dialog.text(key, {"name": newest.get("name", "")})
	(card.find_child("Title", true, false) as Label).text = caption
	(card.find_child("Text", true, false) as Label).text = dialog.text("players.textures.text" if empty else "players.textures.late")
	var action: Control = card.find_child("Prepare", true, false)
	action.set_meta("button_caption", action_caption)
	dialog._accessible(action, action_caption)
	dialog._button_part(action).set_state(false, state == "cancelling", action_caption)
	action.visible = state != "cancelling"
	if empty:
		(card.find_child("Meanwhile", true, false) as Label).text = dialog.text("players.textures.meanwhile")
	if cancel:
		(card.find_child("State", true, false) as Label).text = dialog.text("textures.cancelling" if state == "cancelling" else "textures.preparing")
		var done := int(textures.get("done", 0))
		var total := int(textures.get("total", 0))
		var progress := card.find_child("Progress", true, false) as Label
		progress.text = dialog.text("textures.running", {"done": done, "total": total})
		progress.visible = total > 0
		var bar := card.find_child("Bar", true, false) as ProgressBar
		bar.visible = total > 0
		bar.max_value = maxi(1, total)
		bar.value = done


func _emit_texture(command: String) -> void:
	dialog.command.emit(command, {})


func _build_report() -> void:
	report_view = VBoxContainer.new()
	report_view.name = "Report"
	report_view.hide()
	_report_text = TextEdit.new()
	_report_text.name = "Text"
	_report_text.editable = false
	_report_text.context_menu_enabled = false
	_report_text.set_meta("keep_pointer_selection", true)
	_report_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_report_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	report_view.add_child(_report_text)
	var actions := HFlowContainer.new()
	report_view.add_child(actions)
	_report_copy = dialog._action_button(actions, "CopyReport", "main", dialog.text("players.copy_report"), _copy_report)
	_report_maker = dialog.options.get("make_button")
	_report_feedback = _label(actions, "Feedback", "", 24, "good")
	_report_feedback.hide()
	_report_feedback_timer = Timer.new()
	_report_feedback_timer.one_shot = true
	_report_feedback_timer.wait_time = 1.5
	_report_feedback_timer.timeout.connect(clear_feedback)
	report_view.add_child(_report_feedback_timer)


func _show_report(id: String) -> void:
	_report_return = get_viewport().gui_get_focus_owner()
	var provider: Callable = dialog.options.get("report", Callable())
	var result: Variant = provider.call(id) if provider.is_valid() else ""
	_report_text.text = result if result is String else ""
	_report_text.scroll_vertical = 0
	_report_scroll = dialog._page_scroll_position()
	report_id = id
	report_opening += 1
	var copy_parent: Control = _report_copy.get_parent()
	copy_parent.remove_child(_report_copy)
	_report_copy.queue_free()
	_report_copy = dialog._action_button(copy_parent, "CopyReport", "main", dialog.text("players.copy_report"), _copy_report)
	copy_parent.move_child(_report_copy, 0)
	clear_feedback()
	dialog._refresh("player_report")
	dialog._queue_page_scroll(0)
	dialog._focus_target(dialog._back)


func scroll_report(pages: int) -> void:
	_report_text.scroll_vertical += _report_text.get_visible_line_count() * pages


func hide_report() -> void:
	report_id = ""
	dialog._refresh("player_report")
	dialog._queue_page_scroll(_report_scroll)
	if is_instance_valid(_report_return):
		dialog._focus_target(_report_return)
	else:
		dialog.retake_focus()
	dialog._schedule_focus_reveal()


func _sync_report_copy() -> void:
	var available := false
	if not report_id.is_empty():
		var players: Dictionary = dialog.sections.values.get("players", {})
		for problem in players.get("problems", []) + players.get("solved", []):
			if problem.get("id", "") == report_id and problem.get("report", false):
				available = true
				break
	if not available and _report_copy.has_focus():
		dialog._focus_target(dialog._back)
	_report_copy.visible = available


func _copy_report() -> void:
	if _report_copy.is_visible_in_tree():
		dialog._request_report_copy(report_id, report_opening)


func copy_feedback(ok: bool) -> void:
	_report_feedback.text = dialog.text("copied.ok" if ok else "copied.x")
	_report_feedback.set_meta("colour", "good" if ok else "danger")
	_report_feedback.show()
	_style_tree(_report_feedback)
	_report_feedback_timer.start()


func clear_feedback() -> void:
	_report_feedback_timer.stop()
	_report_feedback.hide()


func layout() -> void:
	if not is_node_ready():
		return
	var u: float = dialog.unit
	add_theme_constant_override("separation", roundi((ITEM_GAP if _intro.visible else 14) * u))
	_sync_row_styles()
	_style_tree(_intro)
	_style_tree(_hint)
	_style_tree(_detail)
	dialog._font(_dropped, 24, "muted")
	dialog._font(_unreached, 24, "muted")
	_style_earlier()
	_report_text.add_theme_font_size_override("font_size", maxi(1, roundi(24 * u)))
	_report_text.add_theme_color_override("font_color", dialog.colours.text)
	_report_text.add_theme_stylebox_override("normal", dialog._flat("raised", 10))
	_report_text.add_theme_stylebox_override("read_only", dialog._flat("raised", 10))
	_report_text.add_theme_stylebox_override("focus", dialog._focus_style(10))
	_report_text.add_theme_color_override("font_readonly_color", dialog.colours.text)
	_report_text.custom_minimum_size.y = maxf(180 * u, dialog.page_body.size.y - 100 * u)
	dialog._localize_control(_report_text)
	dialog._accessible(_report_text, dialog.text("players.report"))
	if _report_feedback.visible:
		_report_feedback.text = dialog.text("copied.ok" if _report_feedback.get_meta("colour") == "good" else "copied.x")
	if _report_maker != dialog.options.get("make_button"):
		var actions: Control = _report_copy.get_parent()
		actions.remove_child(_report_copy)
		_report_copy.queue_free()
		_report_copy = dialog._action_button(actions, "CopyReport", "main", dialog.text("players.copy_report"), _copy_report)
		actions.move_child(_report_copy, 0)
		_report_maker = dialog.options.get("make_button")
	_report_copy.set_meta("button_caption", dialog.text("players.copy_report"))
	dialog._button_part(_report_copy).set_state(false, false, dialog.text("players.copy_report"))
	dialog._accessible(_report_copy, dialog.text("players.copy_report"))
	_sync_report_copy()
	_style_tree(_report_copy.get_parent())
	_schedule_headers()


func _sync_row_styles() -> void:
	var u: float = dialog.unit
	if _styled_unit == u and _styled_colours == dialog.colours and _styled_font == dialog.get_theme_default_font() \
			and _styled_language == dialog._catalogue.tag:
		return
	_styled_unit = u
	_styled_colours = dialog.colours.duplicate()
	_styled_font = dialog.get_theme_default_font()
	_styled_language = dialog._catalogue.tag
	# Reserve the height required by the locale before creating any lazy rows.
	# Measure with the same Label and fonts used by the populated headers.
	var sample := Label.new()
	sample.hide()
	sample.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(sample)
	sample.text = dialog.text("players.choosing")
	dialog._font(sample, 28, "text", true)
	var title_height := maxf(34, sample.get_minimum_size().y / u)
	sample.text = dialog.text("players.progress", {"step": 1, "steps": 6})
	dialog._font(sample, 24, "muted")
	var line_height := maxf(30, sample.get_minimum_size().y / u)
	sample.free()
	_header_height = maxf(80, title_height + line_height)
	_row_card = dialog._flat("raised", 12)
	for side in [SIDE_LEFT, SIDE_RIGHT, SIDE_TOP, SIDE_BOTTOM]:
		_row_card.set_content_margin(side, (16 if side in [SIDE_LEFT, SIDE_RIGHT] else 8) * u)
	_row_focus = dialog._focus_style(10)
	_open_card.add_theme_stylebox_override("panel", _row_card)
	_open_body.add_theme_constant_override("separation", roundi(8 * u))
	for header in _rows.values():
		header.focus_style = _row_focus
		header.queue_redraw()
		header.custom_minimum_size.y = _header_height * u
		if header.get_meta("populated"):
			_style_header(header)


func _style_header(header: HeaderButton) -> void:
	var icon := header.get_node("Icon") as TextureRect
	icon.modulate = dialog.colours[header.get_meta("colour")]
	var arrow := header.get_node("Arrow") as TextureRect
	arrow.modulate = dialog.colours.muted
	var title := header.get_node("Title") as Label
	var line := header.get_node("Line") as Label
	dialog._font(title, 28, "text", true)
	dialog._font(line, 24, header.get_meta("line_colour"))
	_anchor_rect(icon, HeaderAnchor.LEFT, 4, (_header_height - 38) / 2, 38, 38)
	var title_height := maxf(34, title.get_minimum_size().y / dialog.unit)
	var line_height := maxf(30, line.get_minimum_size().y / dialog.unit)
	var top := (_header_height - title_height - line_height) / 2
	_anchor_rect(title, HeaderAnchor.STRETCH, 58, top, -42, title_height)
	_anchor_rect(line, HeaderAnchor.STRETCH, 58, top + title_height, -42, line_height)
	_anchor_rect(arrow, HeaderAnchor.RIGHT, -30, (_header_height - 26) / 2, 26, 26)


func _anchor_rect(control: Control, mode: HeaderAnchor, x: float, y: float, width: float, height: float) -> void:
	var u: float = dialog.unit
	control.anchor_left = 1.0 if mode == HeaderAnchor.RIGHT else 0.0
	control.anchor_right = 0.0 if mode == HeaderAnchor.LEFT else 1.0
	control.offset_left = x * u
	control.offset_top = y * u
	control.offset_right = (width if mode == HeaderAnchor.STRETCH else x + width) * u
	control.offset_bottom = (y + height) * u


func _style_earlier() -> void:
	var u: float = dialog.unit
	_earlier.custom_minimum_size.y = 50 * u
	dialog._localize_control(_earlier)
	_earlier.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_earlier.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_earlier.expand_icon = true
	_earlier.add_theme_constant_override("icon_max_width", roundi(24 * u))
	_earlier.add_theme_font_size_override("font_size", maxi(1, roundi(24 * u)))
	_earlier.add_theme_color_override("font_color", dialog.colours.muted)
	_earlier.add_theme_color_override("icon_normal_color", dialog.colours.muted)
	for state in ["normal", "hover", "pressed"]:
		_earlier.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	_earlier.add_theme_stylebox_override("focus", dialog._focus_style(10))
