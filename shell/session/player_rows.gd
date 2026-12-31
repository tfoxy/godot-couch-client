extends VBoxContainer
## Keep the button itself while a player is listed, even when the host moves the row.

const Texts = preload("res://shell/ui/texts.gd")

signal picked(id: String)

const Host = preload("host.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")

class Row extends Button:
	var portrait := TextureRect.new()
	var label := Label.new()
	var details := Label.new()
	var reason := Label.new()
	var path := ""

	func _ready() -> void:
		var margin := MarginContainer.new()
		add_child(margin)
		margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var gap := get_theme_constant("space_2", "Couch")
		for side: String in ["left", "top", "right", "bottom"]:
			margin.add_theme_constant_override("margin_" + side, gap)
		var line := HBoxContainer.new()
		margin.add_child(line)
		line.add_theme_constant_override("separation", gap)
		portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		portrait.custom_minimum_size = Vector2.ONE * get_theme_constant("bar", "Couch")
		portrait.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		portrait.hide()
		line.add_child(portrait)
		var column := VBoxContainer.new()
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		line.add_child(column)
		column.add_child(label)
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		column.add_child(reason)
		reason.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		reason.add_theme_color_override("font_color", get_theme_color("warn", "Couch"))
		line.add_child(details)
		details.add_theme_color_override("font_color", get_theme_color("accent", "Couch"))
		for child: Control in [margin, line, portrait, column, label, details, reason]:
			child.mouse_filter = Control.MOUSE_FILTER_IGNORE
		margin.minimum_size_changed.connect(func() -> void:
			custom_minimum_size.y = maxf(get_theme_constant("touch", "Couch"), margin.get_combined_minimum_size().y))

	func update_player(item: Dictionary) -> void:
		disabled = not item.joinable
		focus_mode = Control.FOCUS_NONE if disabled else Control.FOCUS_ALL
		label.text = Layout.display_text(item.name)
		var notes := PackedStringArray()
		if item.get("host", false):
			notes.append(Texts.t("common.host"))
		if item.devices >= 2:
			notes.append(Texts.plural("join.devices", int(item.devices)))
		details.text = " · ".join(notes)
		details.visible = not notes.is_empty()
		reason.text = Layout.display_text(item.get("reason", "")) if disabled else ""
		reason.visible = not reason.text.is_empty()
		var said := ""
		for part: String in [label.text, details.text, reason.text]:
			if not part.is_empty():
				said = part if said.is_empty() else Texts.t("accessibility.words", {"first": said, "second": part})
		accessibility_name = said.strip_edges()
		path = item.get("icon", "")

	func set_icon_texture(texture: Texture2D) -> void:
		portrait.texture = texture
		portrait.visible = texture != null


## Workers only touch their own image. Texture allocation belongs to the main thread.
class Decode:
	var image := Image.new()
	var task: int

	func run(bytes: PackedByteArray, type: String) -> void:
		var result := ERR_FILE_UNRECOGNIZED
		if type == "image/png" and bytes.slice(0, 8) == "89504e470d0a1a0a".hex_decode():
			result = image.load_png_from_buffer(bytes)
		elif type == "image/webp" and bytes.slice(0, 4) == "RIFF".to_ascii_buffer() \
				and bytes.slice(8, 12) == "WEBP".to_ascii_buffer():
			result = image.load_webp_from_buffer(bytes)
		if result != OK:
			image = null


var buttons: Dictionary[String, Row] = {}
var _icons: Dictionary[String, Texture2D] = {}
var _jobs: Array[Decode] = []
var _epoch := 0


func clear() -> void:
	_epoch += 1
	_icons.clear()
	for button: Row in buttons.values():
		remove_child(button)
		button.queue_free()
	buttons.clear()


func display(host: Host, players: Array) -> void:
	var kept := {}
	var paths := {}
	for index: int in players.size():
		var item: Dictionary = players[index]
		var id: String = item.id
		kept[id] = true
		if not buttons.has(id):
			var button := Row.new()
			button.pressed.connect(picked.emit.bind(id))
			buttons[id] = button
			add_child(button)
		var row := buttons[id]
		move_child(row, index)
		row.update_player(item)
		row.set_icon_texture(_icons.get(row.path))
		if not row.path.is_empty():
			paths[row.path] = true
			if not _icons.has(row.path):
				_icons[row.path] = null
				_load_icon(host, row.path, _epoch)
	for id: String in buttons.keys():
		if not kept.has(id):
			var old := buttons[id]
			remove_child(old)
			old.queue_free()
			buttons.erase(id)
	for path: String in _icons.keys():
		if not paths.has(path):
			_icons.erase(path)


func _load_icon(host: Host, path: String, epoch: int) -> void:
	await get_tree().process_frame
	if epoch != _epoch or not _icons.has(path):
		return
	var response := await host.player_icon(path)
	if response.is_empty() or epoch != _epoch or not _icons.has(path):
		return
	var job := Decode.new()
	_jobs.append(job)
	job.task = WorkerThreadPool.add_task(job.run.bind(response.bytes, response.type))
	while not WorkerThreadPool.is_task_completed(job.task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(job.task)
	_jobs.erase(job)
	if epoch != _epoch or not _icons.has(path) or job.image == null:
		return
	_icons[path] = ImageTexture.create_from_image(job.image)
	for button: Row in buttons.values():
		if button.path == path:
			button.set_icon_texture(_icons[path])


func _exit_tree() -> void:
	for job: Decode in _jobs:
		WorkerThreadPool.wait_for_task_completion(job.task)
	_jobs.clear()
