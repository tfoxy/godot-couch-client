extends Control

const Texts = preload("res://shell/ui/texts.gd")

signal closed
signal settings_requested(manifest: Dictionary)

const PackIndex = preload("res://shell/packs/pack_index.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")
const ScreenLayout = preload("screen_layout.gd")
const ConfirmDialog = preload("confirm_dialog.gd")

var pack_index: PackIndex
var mounted_sha: String
var _pending_publisher_id: String

@onready var _cached: VBoxContainer = %Cached
@onready var _trusted: VBoxContainer = %Trusted
@onready var _status: Label = %Status
@onready var _forget_dialog: ConfirmDialog = $ForgetPublisher


func _ready() -> void:
	%Back.pressed.connect(func() -> void: closed.emit())
	_forget_dialog.confirmed.connect(_forget)
	_forget_dialog.cancelled.connect(func() -> void: _pending_publisher_id = "")
	visibility_changed.connect(_on_visibility_changed)
	resized.connect(_fit)
	_fit()


func _notification(what: int) -> void:
	if is_node_ready() and is_visible_in_tree() \
			and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func present() -> void:
	dismiss_prompt()
	show()
	_fit()
	_status.text = ""
	_refresh()


func dismiss_prompt() -> bool:
	_pending_publisher_id = ""
	return _forget_dialog.dismiss()


func _on_visibility_changed() -> void:
	# The confirmation's CanvasLayer stays visible when its parent Control is hidden.
	if not is_visible_in_tree():
		dismiss_prompt()


func _fit() -> void:
	ScreenLayout.fit_phone(self, $SafeArea)


func _refresh() -> void:
	_clear(_cached)
	var packs: Array[Dictionary] = pack_index.list_packs()
	if packs.is_empty():
		_cached.add_child(_label(Texts.t("packs.no_cached_packs")))
	for pack: Dictionary in packs:
		var row := VBoxContainer.new()
		_cached.add_child(row)
		row.add_child(_label("%s %s" % [pack["packId"], pack["packVersion"]]))
		var parts := Time.get_date_string_from_unix_time(int(pack["lastUsedUnix"])).split("-")
		var date := Texts.t("packs.date", {"year": parts[0], "month": parts[1], "day": parts[2]})
		row.add_child(_label(Texts.t("packs.details", {"publisher": pack["publisherName"],
			"size": Texts.number("%.2f" % (pack["size"] / 1e6)), "date": date})))
		var actions := HBoxContainer.new()
		row.add_child(actions)
		actions.add_child(_button(Texts.t("settings.title"), _open_settings.bind(pack["packId"])))
		actions.add_child(_button(Texts.t("packs.remove"), _remove.bind(pack["packId"], pack["sha256"])))

	_clear(_trusted)
	var approvals: Array[Dictionary] = TrustStore.new().approvals()
	if approvals.is_empty():
		_trusted.add_child(_label(Texts.t("packs.no_publisher_approvals")))
	for approval: Dictionary in approvals:
		var row := HBoxContainer.new()
		_trusted.add_child(row)
		var label: Label = _label("%s (%s)" % [approval["name"], approval["id"]])
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(label)
		row.add_child(_button(Texts.t("packs.forget"), _ask_forget.bind(approval["id"], label.text)))


func _open_settings(pack_id: String) -> void:
	var manifest: Dictionary = pack_index.newest_manifest(pack_id)
	if manifest.is_empty():
		_status.text = Texts.t("packs.could_not_read_pack_settings")
		return
	settings_requested.emit(manifest)


func _remove(pack_id: String, sha: String) -> void:
	var result: Error = pack_index.remove(pack_id, sha, mounted_sha)
	if result == ERR_BUSY:
		_status.text = Texts.t("packs.in_use")
	elif result != OK:
		_status.text = Texts.t("packs.could_not_remove_pack")
		print("[shell] could not remove cached pack %s/%s: %s" % [pack_id, sha, error_string(result)])
	else:
		_status.text = ""
		_refresh()


func _ask_forget(publisher_id: String, subject: String) -> void:
	_pending_publisher_id = publisher_id
	_forget_dialog.subject = subject
	_forget_dialog.popup_centered()


func _forget() -> void:
	var publisher_id: String = _pending_publisher_id
	_pending_publisher_id = ""
	if publisher_id.is_empty():
		return
	if TrustStore.new().forget(publisher_id) != OK:
		_status.text = Texts.t("packs.could_not_forget_publisher")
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


func _enter_tree() -> void:
	Texts.localize_scene(self)
