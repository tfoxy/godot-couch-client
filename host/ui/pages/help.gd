extends "page.gd"
## The help subpage has the same numbered steps as the empty Players page.

var _return_scroll := 0


func open_subpage() -> void:
	if dialog._help_open:
		return
	_return_scroll = dialog._page_scroll_position()
	dialog._help_open = true
	dialog._refresh("help")
	dialog._queue_page_scroll(0)
	dialog._focus_target(dialog._back)


func close_subpage() -> void:
	dialog._help_open = false
	dialog._refresh("help")
	dialog._queue_page_scroll(_return_scroll)
	dialog._focus_target(dialog._help)


func refresh(_section: String = "") -> void:
	set_meta("gap", ITEM_GAP)
	_clear(self)
	var steps: Array = []
	for index in range(1, 6):
		steps.append({"title": dialog.text("help.step%d.title" % index),
			"text": dialog.text("help.step%d.text" % index)})
	steps.append_array(dialog.options.get("help", []))
	for index in steps.size():
		_numbered_step(self, index + 1, steps[index].get("title", ""), steps[index].get("text", ""))
		# A mod's own step may be long: its number stays beside the title.
		if index >= 5:
			(get_child(index).get_node("Number") as Control).size_flags_vertical = Control.SIZE_SHRINK_BEGIN
