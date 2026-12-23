extends Control

signal host_selected(origin: String, host_name: String)
signal packs_requested

const Discovery = preload("res://shell/net/discovery.gd")
const HostOrigin = preload("res://shell/net/host_origin.gd")
const SavedHosts = preload("res://shell/net/saved_hosts.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const ScreenLayout = preload("screen_layout.gd")

var layered: bool = false
var mobile_controls := OS.has_feature("mobile")
var edge_settings := OS.has_feature("mobile") and not OS.has_feature("android")
var saved_hosts: SavedHosts
var settings: PlayerSettings

var _discovery: Discovery = Discovery.new()
var _nearby_rows: Dictionary[String, Control] = {}

@onready var _keep_screen_on: CheckButton = %KeepScreenOn
@onready var _area: Control = $SafeArea
@onready var _status: Label = %Status
@onready var _nearby: VBoxContainer = %Nearby
@onready var _saved: VBoxContainer = %Saved
@onready var _player_name: LineEdit = %PlayerName
@onready var _address: LineEdit = %Address


func _ready() -> void:
	add_child(_discovery)
	_discovery.host_found.connect(_add_nearby)
	_discovery.host_lost.connect(_remove_nearby)
	_player_name.focus_exited.connect(_save_name)
	_player_name.text_submitted.connect(func(_value: String) -> void: _player_name.release_focus())
	_address.text_submitted.connect(func(_value: String) -> void: _connect_address())
	%Connect.pressed.connect(_connect_address)
	%Packs.pressed.connect(_open_packs)
	_keep_screen_on.toggled.connect(_save_keep_screen_on)
	resized.connect(_fit)
	_fit()


func _notification(what: int) -> void:
	if not is_node_ready() or not is_visible_in_tree():
		return
	if what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()
	elif what == NOTIFICATION_WM_CLOSE_REQUEST:
		_save_name()


func present(reason: String) -> void:
	%Packs.visible = not layered
	_address.placeholder_text = "192.168.1.5 or https://host" if layered else "host or host:port"
	%SessionHint.visible = layered
	%ShowSettings.visible = layered and mobile_controls
	if layered:
		# Keep nearby hosts in view on short landscape screens.
		var sections := _nearby.get_parent()
		sections.move_child(_nearby, 1)
		sections.move_child(_saved, 2)
		sections.move_child(%Manual, 3)
		%SessionHint.text = "Ctrl+Shift+Alt+S for settings · Ctrl+Shift+Alt+F for fullscreen"
		if mobile_controls:
			%SessionHint.text = "Swipe in from the left edge for settings." if edge_settings else "Back opens settings."
	if layered and reason.is_empty():
		reason = "Choose a host. Prediction needs HTTPS."
	show()
	_fit()
	_status.text = ScreenLayout.display_text(reason)
	_player_name.text = settings.player_name
	_keep_screen_on.set_pressed_no_signal(settings.keep_screen_on)
	_refresh_saved()
	_discovery.start()


func dismiss() -> void:
	_discovery.stop()
	for origin: String in _nearby_rows.keys():
		_remove_nearby(origin)
	hide()


func _fit() -> void:
	ScreenLayout.fit_phone(self, _area)


func _add_nearby(info: Dictionary) -> void:
	if layered and (not info.origin.begins_with("http://") or HostOrigin.session_origin(info.origin).is_empty()):
		return
	var host_name: String = info.name if info.name is String else ""
	_nearby_rows[info.origin] = _add_host(_nearby, info.origin, host_name, false)
	%NoNearby.hide()


func _remove_nearby(origin: String) -> void:
	if not _nearby_rows.has(origin):
		return
	var row: Control = _nearby_rows[origin]
	_nearby_rows.erase(origin)
	_nearby.remove_child(row)
	row.queue_free()
	%NoNearby.visible = _nearby_rows.is_empty()


func _refresh_saved() -> void:
	for row: Node in _saved.get_children():
		if row is HBoxContainer:
			_saved.remove_child(row)
			row.queue_free()
	var entries: Array[Dictionary] = saved_hosts.list()
	%NoSaved.visible = entries.is_empty()
	for entry: Dictionary in entries:
		_add_host(_saved, entry.origin, entry.name, true)


func _add_host(list: VBoxContainer, origin: String, host_name: String, can_forget: bool) -> Control:
	var row := HBoxContainer.new()
	var choose := Button.new()
	var address: String = ScreenLayout.display_text(origin)
	var title: String = ScreenLayout.display_text(host_name).strip_edges()
	var show_title: bool = not title.is_empty() and title != address
	choose.custom_minimum_size.y = 54 if show_title else 44
	choose.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	choose.pressed.connect(_select.bind(origin, host_name))
	row.add_child(choose)
	if show_title:
		_add_line(choose, title, 4.0, 25.0, 17)
	_add_line(choose, address, 26.0 if show_title else 8.0, 50.0 if show_title else 36.0, 15)
	if layered and origin.begins_with("http://"):
		var top := 48.0 if show_title else 30.0
		choose.custom_minimum_size.y = top + 28.0
		var warning := _add_line(choose, "Unencrypted local connection", top, top + 24.0, 15)
		warning.add_theme_color_override("font_color", Color(1, 0.8, 0.47))
	if can_forget:
		var forget := Button.new()
		forget.text = "Forget"
		forget.custom_minimum_size.x = 80
		forget.pressed.connect(_forget.bind(origin))
		row.add_child(forget)
	list.add_child(row)
	return row


func _add_line(button: Button, value: String, top: float, bottom: float, font_size: int) -> Label:
	var line := Control.new()
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.clip_contents = true
	button.add_child(line)
	line.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	line.offset_left = 12.0
	line.offset_right = -12.0
	line.offset_top = top
	line.offset_bottom = bottom
	var label := Label.new()
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.add_theme_font_size_override("font_size", font_size)
	label.text = value
	line.add_child(label)
	label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	label.offset_top = top - bottom
	label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	return label


func _forget(origin: String) -> void:
	saved_hosts.forget(origin)
	_refresh_saved()


func _connect_address() -> void:
	var entered := _address.text.strip_edges()
	var address := HostOrigin.entered_address(entered) if layered else entered
	var origin: String = HostOrigin.session_origin(address) if layered else HostOrigin.from_address(address)
	if origin.is_empty():
		_status.text = "Use private IPv4 or start with https://" if layered else "Enter a host or host:port."
		return
	# An accepted join link gives way to the host it named.
	if address != entered:
		_address.text = origin
	_select(origin, origin)


func _select(origin: String, host_name: String) -> void:
	_save_name()
	var name: String = host_name if not ScreenLayout.display_text(host_name).strip_edges().is_empty() else origin
	host_selected.emit(origin, name)


func _save_name() -> void:
	if settings == null:
		return
	var normalized: String = settings.normalize(_player_name.text)
	if settings.save_name(normalized) != OK:
		_status.text = "Could not save your name."
		return
	_player_name.text = settings.player_name


func _open_packs() -> void:
	_save_name()
	packs_requested.emit()


func _save_keep_screen_on(on: bool) -> void:
	if settings.save_keep_screen_on(on) != OK:
		_keep_screen_on.set_pressed_no_signal(settings.keep_screen_on)
		_status.text = "Could not save the screen setting."
