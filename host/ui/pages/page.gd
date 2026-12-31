extends VBoxContainer
## Shared layout for the dialog pages.

const PAIR_GAP := 4
const ITEM_GAP := 26
const SECTION_HEADING_GAP := 12

var dialog: Control


func _init(host: Control) -> void:
	dialog = host


func _label(parent: Control, node_name: String, caption: String, points: int, colour: String, bold: bool = false) -> Label:
	var label: Label = dialog._wrap_label(parent, node_name)
	label.text = caption
	label.set_meta("points", points)
	label.set_meta("colour", colour)
	label.set_meta("bold", bold)
	return label


func _stack(parent: Control, node_name: String, gap: int) -> VBoxContainer:
	var stack := VBoxContainer.new()
	stack.name = node_name
	stack.set_meta("gap", gap)
	stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(stack)
	return stack


func _numbered_step(parent: Control, index: int, title: String, description: String) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var number := _label(row, "Number", str(index), 28, "text", true)
	number.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	number.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	number.set_meta("number", true)
	var lines := _stack(row, "Lines", PAIR_GAP)
	_label(lines, "Title", title, 28, "text", true)
	_label(lines, "Text", description, 24, "muted")


func _clear(parent: Control) -> void:
	for child in parent.get_children():
		parent.remove_child(child)
		child.queue_free()


func _style_tree(node: Node) -> void:
	var u: float = dialog.unit
	if node is Control and node.has_meta("button_caption"):
		var caption: String = node.get_meta("button_caption")
		var style_role: String = node.get_meta("style", node.get_meta("button_role"))
		dialog._style_action(node, style_role, 26)
		if style_role == "quiet" and dialog._button_part(node).builtin:
			for state in ["normal", "hover", "pressed"]:
				node.add_theme_stylebox_override(state, dialog._flat("surface", 10))
		node.custom_minimum_size = Vector2(minf(dialog.page_body.size.x / u - 44, dialog._caption_width(caption, 26) + 44), 54) * u
		return
	if node is Label and node.has_meta("points"):
		dialog._font(node, node.get_meta("points"), node.get_meta("colour"), node.get_meta("bold"))
		if node.get_parent() is HFlowContainer:
			var width: float = dialog._caption_width(node.text, node.get_meta("points"))
			node.custom_minimum_size.x = minf(width + 2, dialog.page_body.size.x / u - 60) * u
		if node.get_meta("number", false):
			var style: StyleBoxFlat = dialog._flat("raised", 22)
			node.add_theme_stylebox_override("normal", style)
			node.custom_minimum_size = Vector2(44, 44) * u
	elif node is TextureRect and node.has_meta("size"):
		var side: float = node.get_meta("size")
		node.custom_minimum_size = Vector2(side, side) * u
		node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		node.modulate = dialog.colours[node.get_meta("colour")]
	elif node is BoxContainer:
		node.add_theme_constant_override("separation", roundi(float(node.get_meta("gap", 16 if node is HBoxContainer else 12)) * u))
	elif node is HFlowContainer:
		node.add_theme_constant_override("h_separation", roundi(12 * u))
		node.add_theme_constant_override("v_separation", roundi(10 * u))
	elif node is PanelContainer and node.has_meta("card"):
		var style: StyleBoxFlat = dialog._flat(node.get_meta("card"), 12)
		for side in [SIDE_LEFT, SIDE_RIGHT, SIDE_TOP, SIDE_BOTTOM]:
			style.set_content_margin(side, 18 * u)
		node.add_theme_stylebox_override("panel", style)
	elif node is ProgressBar:
		node.custom_minimum_size.y = 16 * u
		node.add_theme_stylebox_override("background", dialog._flat("ground", 8))
		node.add_theme_stylebox_override("fill", dialog._flat("accent", 8))
	for child in node.get_children():
		_style_tree(child)


func _caption(control: Control, caption: String) -> void:
	if caption == control.get_meta("button_caption"):
		return
	control.set_meta("button_caption", caption)
	dialog._button_part(control).set_state(false, false, caption)
	dialog._accessible(control, caption)


func _send(name: String, args: Dictionary = {}) -> void:
	dialog.command.emit(name, args)


func layout() -> void:
	_style_tree(self)
