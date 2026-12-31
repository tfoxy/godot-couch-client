extends "page.gd"
## The selected mode is always the value acknowledged by the consuming mod.

const ChoiceRow := preload("choice_row.gd")
var _intro: Label
var _modes: VBoxContainer
var _rows: Dictionary = {}


static func first_mode(data: Dictionary) -> bool:
	var modes: Array = data.get("modes", [])
	return data.get("available", false) and not modes.is_empty() and data.get("mode", "") == modes[0].get("id", "")


func _ready() -> void:
	_intro = _label(self, "Intro", "", 26, "muted")
	_modes = VBoxContainer.new()
	_modes.name = "Modes"
	add_child(_modes)


func refresh(_section: String = "") -> void:
	_intro.text = dialog.text("couch_play.intro")
	var data: Dictionary = dialog.sections.values.get("couch_play", {})
	var seen: Array[String] = []
	for mode in data.get("modes", []):
		var id: String = mode.get("id", "")
		if id in seen:
			continue
		var handler := _send.bind("set_couch_play", {"id": id})
		var chosen: bool = data.get("mode", "") == id
		var restore_focus := false
		if not _rows.has(id):
			var row := ChoiceRow.new(dialog, handler, true)
			_modes.add_child(row)
			_rows[id] = row
		var row: ChoiceRow = _rows[id]
		if row._on != chosen:
			restore_focus = row.button.has_focus()
			row.replace_button(handler)
		var title: String = mode.get("title", "")
		var description: String = mode.get("text", "")
		var spoken: String = title + "\n" + description + "\n" + dialog.text("choice.selected" if chosen else "choice.unselected")
		row.refresh(title, description, chosen, false, spoken)
		if restore_focus:
			dialog._focus_target(row.button)
		_modes.move_child(row, seen.size())
		seen.append(id)
	for id in _rows.keys():
		if id not in seen:
			var row: ChoiceRow = _rows[id]
			_modes.remove_child(row)
			row.queue_free()
			_rows.erase(id)


func layout() -> void:
	super()
	for row in _rows.values():
		row.layout()
