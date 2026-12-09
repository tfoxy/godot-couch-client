extends Control

signal closed
signal settings_requested(manifest: Dictionary)

const PackIndex = preload("res://shell/packs/pack_index.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")
const ScreenLayout = preload("screen_layout.gd")

var pack_index: PackIndex
var mounted_sha: String

@onready var _cached: VBoxContainer = %Cached
@onready var _trusted: VBoxContainer = %Trusted
@onready var _status: Label = %Status


func _ready() -> void:
	%Back.pressed.connect(func() -> void: closed.emit())
	resized.connect(_fit)
	_fit()


func _notification(what: int) -> void:
	if is_node_ready() and is_visible_in_tree() \
			and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func present() -> void:
	show()
	_fit()
	_status.text = ""
	_refresh()


func _fit() -> void:
	ScreenLayout.fit_phone(self, $SafeArea)


func _refresh() -> void:
	_clear(_cached)
	var packs: Array[Dictionary] = pack_index.list_packs()
	if packs.is_empty():
		_cached.add_child(_label("No cached packs"))
	for pack: Dictionary in packs:
		var row := VBoxContainer.new()
		_cached.add_child(row)
		row.add_child(_label("%s %s" % [pack["packId"], pack["packVersion"]]))
		var date: String = Time.get_date_string_from_unix_time(int(pack["lastUsedUnix"]))
		row.add_child(_label("%s · %.2f MB · Last used %s" % [pack["publisherName"], pack["size"] / 1e6, date]))
		var actions := HBoxContainer.new()
		row.add_child(actions)
		actions.add_child(_button("Settings", _open_settings.bind(pack["packId"])))
		actions.add_child(_button("Remove", _remove.bind(pack["packId"], pack["sha256"])))

	_clear(_trusted)
	var approvals: Array[Dictionary] = TrustStore.new().approvals()
	if approvals.is_empty():
		_trusted.add_child(_label("No publisher approvals"))
	for approval: Dictionary in approvals:
		var row := HBoxContainer.new()
		_trusted.add_child(row)
		var label: Label = _label("%s (%s)" % [approval["name"], approval["id"]])
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(label)
		row.add_child(_button("Forget", _forget.bind(approval["id"])))


func _open_settings(pack_id: String) -> void:
	var manifest: Dictionary = pack_index.newest_manifest(pack_id)
	if manifest.is_empty():
		_status.text = "Could not read pack settings."
		return
	settings_requested.emit(manifest)


func _remove(pack_id: String, sha: String) -> void:
	var result: Error = pack_index.remove(pack_id, sha, mounted_sha)
	if result == ERR_BUSY:
		_status.text = "In use"
	elif result != OK:
		_status.text = "Could not remove pack."
		print("[shell] could not remove cached pack %s/%s: %s" % [pack_id, sha, error_string(result)])
	else:
		_status.text = ""
		_refresh()


func _forget(publisher_id: String) -> void:
	if TrustStore.new().forget(publisher_id) != OK:
		_status.text = "Could not forget publisher."
	else:
		_status.text = ""
		_refresh()


static func _clear(container: Container) -> void:
	for child: Node in container.get_children():
		container.remove_child(child)
		child.queue_free()


static func _label(value: String) -> Label:
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.text = ScreenLayout.display_text(value)
	return label


static func _button(title: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = title
	button.custom_minimum_size.y = 44
	button.pressed.connect(action)
	return button
