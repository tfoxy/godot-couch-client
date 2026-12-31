extends "page.gd"

const Sections := preload("../sections.gd")
## Texture preparation is a host job. The dialog only displays its latest snapshot.

var _status: Label
var _progress: Label
var _bar: ProgressBar
var _explanation: Label
var _remaining: Label
var _actions: HFlowContainer
var _action: Control
var _action_spec: Dictionary = {}
var _what: Label
var _description: Label
var _who: Label
var _phones: VBoxContainer
var _phone_data: Array = []


func _ready() -> void:
	set_meta("gap", ITEM_GAP)
	var card := PanelContainer.new()
	card.name = "Status"
	card.set_meta("card", "raised")
	add_child(card)
	var body := VBoxContainer.new()
	card.add_child(body)
	var top := HBoxContainer.new()
	body.add_child(top)
	_status = _label(top, "State", "", 28, "text", true)
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_progress = _label(top, "Progress", "", 26, "muted")
	_progress.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_bar = ProgressBar.new()
	_bar.name = "Bar"
	_bar.show_percentage = false
	body.add_child(_bar)
	_remaining = _label(body, "Remaining", "", 24, "warn")
	var bottom := BoxContainer.new()
	body.add_child(bottom)
	_explanation = _label(bottom, "Explanation", "", 24, "muted")
	_explanation.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_actions = HFlowContainer.new()
	_actions.size_flags_horizontal = Control.SIZE_SHRINK_END
	_actions.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bottom.add_child(_actions)
	var description := _stack(self, "DescriptionSection", PAIR_GAP)
	_what = _label(description, "What", "", 28, "text", true)
	_description = _label(description, "Description", "", 26, "muted")
	var benefits := _stack(self, "Benefits", SECTION_HEADING_GAP)
	_who = _label(benefits, "Who", "", 28, "text", true)
	_phones = _stack(benefits, "Phones", ITEM_GAP)


func refresh(section: String = "") -> void:
	var data: Dictionary = dialog.sections.values.get("textures", {})
	var state: String = data.get("state", "none")
	var done := int(data.get("done", 0))
	var total := int(data.get("total", 0))
	var left := int(data.get("left", 0))
	var failed := int(data.get("failed", 0))
	var status_key: String = {"running": "textures.preparing", "cancelling": "textures.cancelling",
		"ready": "textures.ready", "partial": "textures.partial", "failed": "textures.failed"}.get(state, "textures.none")
	var outdated := (state == "partial" and failed == 0) or (state == "none" and left > 0)
	if outdated:
		status_key = "textures.new"
	_status.text = dialog.text(status_key)
	_progress.text = dialog.text("textures.running", {"done": done, "total": total})
	_progress.visible = total > 0
	_bar.visible = total > 0
	_bar.max_value = maxi(1, total)
	_bar.value = done
	var remaining: PackedStringArray = []
	if left > 0 and state not in ["running", "cancelling"]:
		remaining.append(dialog.text("textures.left", {"count": left}, left))
	if failed > 0:
		remaining.append(dialog.text("textures.failures", {"count": failed}, failed))
	_remaining.text = "\n".join(remaining)
	_remaining.visible = not remaining.is_empty()
	_explanation.text = dialog.text("textures.keep" if state in ["running", "cancelling"] else "players.textures.meanwhile")
	var caption_key := {"none": "players.textures.prepare", "running": "players.textures.cancel",
		"ready": "textures.check", "partial": "textures.retry", "failed": "textures.retry"}.get(state, "") as String
	if outdated:
		caption_key = "players.textures.prepare"
	var command := "cancel_textures" if state == "running" else "prepare_textures"
	var spec := {"command": command, "maker": dialog.options.get("make_button"), "caption_key": caption_key, "visible": not caption_key.is_empty()}
	if spec != _action_spec:
		_clear(_actions)
		_action = null
		if spec.visible:
			_action = dialog._action_button(_actions, "Action", "quiet" if state == "running" else "main",
				dialog.text(caption_key), _send.bind(command))
		_action_spec = spec
	if is_instance_valid(_action):
		_caption(_action, dialog.text(caption_key))
	_actions.visible = is_instance_valid(_action)
	_what.text = dialog.text("textures.what")
	_description.text = dialog.text("textures.description")
	_who.text = dialog.text("textures.who")
	var phones := Sections.texture_devices(data)
	if phones != _phone_data or section.is_empty():
		_phone_data = phones
		_clear(_phones)
		for phone in phones:
			var row := HBoxContainer.new()
			_phones.add_child(row)
			var kind: String = phone.get("kind", "unknown")
			var icon: TextureRect = dialog._add_icon(row, "Icon", kind)
			icon.set_meta("size", 42)
			icon.set_meta("colour", "muted")
			var labels := _stack(row, "Lines", PAIR_GAP)
			_label(labels, "Name", phone.get("name", ""), 28, "text", true)
			_label(labels, "Kind", dialog.text("device.tablet" if kind == "tablet" else "device.phone"), 24, "muted")
	_who.get_parent().visible = not phones.is_empty()


func layout() -> void:
	super()
	# The count and action are sized to their own text, leaving the other
	# column free to wrap at narrow window sizes.
	_progress.custom_minimum_size.x = dialog._caption_width(_progress.text, 26) * dialog.unit
	if is_instance_valid(_action):
		_actions.custom_minimum_size.x = _action.custom_minimum_size.x
		var u: float = dialog.unit
		(_actions.get_parent() as BoxContainer).vertical = dialog.page_body.size.x - 52 * u - _action.custom_minimum_size.x < 220 * u
	else:
		_actions.custom_minimum_size.x = 0
