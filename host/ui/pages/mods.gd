extends "page.gd"
## The mod owns the settings and the dependency question. A toggle is a request.

const ChoiceRow := preload("choice_row.gd")
var _list: VBoxContainer
var _intro: Label
var _footer: Label
var _optional: VBoxContainer
var _always: VBoxContainer
var _optional_title: Label
var _always_title: Label
var _rows: Dictionary = {}
var _question: VBoxContainer
var _question_text: Label
var _names: Label
var _answers: HFlowContainer
var _confirm: Control
var _cancel: Control
var _maker: Variant
var _asking := false
var _shown_ask: Variant
var _return_id := ""
var _focus_question := false
var _focus_cancel := false
var _focus_return := false


func _ready() -> void:
	_list = _stack(self, "List", 24)
	_intro = _label(_list, "Intro", "", 26, "muted")
	_optional = _stack(_list, "Optional", 16)
	_optional_title = _label(_optional, "Title", "", 28, "text", true)
	_always = _stack(_list, "Always", 16)
	_always_title = _label(_always, "Title", "", 28, "text", true)
	_footer = _label(_list, "Footer", "", 24, "muted")
	_question = VBoxContainer.new()
	_question.name = "Question"
	add_child(_question)
	_question.hide()
	_question_text = _label(_question, "Text", "", 28, "text", true)
	_names = _label(_question, "Names", "", 26, "text")
	_answers = HFlowContainer.new()
	_question.add_child(_answers)
	_make_answers()


func _make_answers() -> void:
	_clear(_answers)
	_confirm = dialog._action_button(_answers, "Confirm", "main", dialog.text("mods.confirm"), _send.bind("confirm_mods"))
	_cancel = dialog._action_button(_answers, "Cancel", "quiet", dialog.text("mods.cancel"), _send.bind("cancel_mods"))
	_maker = dialog.options.get("make_button")


func refresh(_section: String = "") -> void:
	var data: Dictionary = dialog.sections.values.get("mods", {})
	var note: String = data.get("note", "")
	_intro.text = dialog.text("mods.intro") + " " + (note if not note.is_empty() else dialog.text("mods.change"))
	_footer.text = dialog.text("mods.footer")
	_optional_title.text = dialog.text("mods.optional")
	_always_title.text = dialog.text("mods.always")
	var seen: Array[String] = []
	var optional_index := 1
	var always_index := 1
	var restore_focus: Control
	for item in data.get("entries", []):
		var id: String = item.get("id", "")
		if id in seen:
			continue
		var locked: bool = item.get("locked", false)
		var on: bool = item.get("on", false)
		var always_on := locked and on
		var group := _always if always_on else _optional
		var row: ChoiceRow = _rows.get(id)
		var focused := false
		if row == null:
			row = ChoiceRow.new(dialog, _toggle.bind(id), false)
			group.add_child(row)
			_rows[id] = row
		else:
			focused = row.button.has_focus()
			if row._locked != locked or row._on != on:
				row.replace_button(_toggle.bind(id))
		if row.get_parent() != group:
			row.reparent(group)
			dialog._path_order.clear()
		var title: String = item.get("name", "")
		var line: String = item.get("line", "")
		var status: String = dialog.text("mods.on" if on else "mods.off")
		var spoken: String = title + "\n" + status
		if locked:
			spoken += "\n" + dialog.text("mods.always" if on else "mods.locked")
		if not line.is_empty():
			spoken += "\n" + line
		row.refresh(title, line if not line.is_empty() else status, on, locked, spoken)
		if focused and not row.button.has_focus():
			restore_focus = row.button
		group.move_child(row, always_index if always_on else optional_index)
		if always_on:
			always_index += 1
		else:
			optional_index += 1
		seen.append(id)
	for id in _rows.keys():
		if id not in seen:
			var row: ChoiceRow = _rows[id]
			row.get_parent().remove_child(row)
			row.queue_free()
			_rows.erase(id)
	_optional.visible = optional_index > 1
	_always.visible = always_index > 1
	var ask: Variant = data.get("ask")
	var asking: bool = ask is Dictionary
	if _maker != dialog.options.get("make_button") or ask != _shown_ask:
		if asking and _asking:
			_focus_cancel = _cancel.has_focus()
			_focus_question = _confirm.has_focus() or _focus_cancel
		_make_answers()
		_shown_ask = ask
	_caption(_confirm, dialog.text("mods.confirm"))
	_caption(_cancel, dialog.text("mods.cancel"))
	if asking != _asking:
		_focus_question = asking
		_focus_cancel = false
		_focus_return = not asking
	_asking = asking
	_list.visible = not asking
	_question.visible = asking
	if asking:
		_question_text.text = ask.get("text", "")
		_names.text = "\n".join(ask.get("names", []))
	elif is_instance_valid(restore_focus):
		dialog._focus_target(restore_focus)


func _toggle(id: String) -> void:
	for entry in dialog.sections.values.get("mods", {}).get("entries", []):
		if entry.get("id", "") == id:
			if not entry.get("locked", false):
				_return_id = id
				_send("toggle_mod", {"id": id})
			return


func focus_after_refresh() -> void:
	if not is_visible_in_tree():
		return
	if _focus_question:
		_focus_question = false
		dialog._focus_target(_cancel if _focus_cancel else _confirm)
		_focus_cancel = false
		dialog._schedule_focus_reveal()
	elif _focus_return:
		_focus_return = false
		var row: ChoiceRow = _rows.get(_return_id)
		if is_instance_valid(row):
			dialog._focus_target(row.button)
			dialog._schedule_focus_reveal()


func cancel_question() -> bool:
	if not _asking or not is_visible_in_tree():
		return false
	_send("cancel_mods")
	return true


func layout() -> void:
	super()
	for row in _rows.values():
		row.layout()
