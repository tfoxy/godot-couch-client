extends Control

const Texts = preload("res://shell/ui/texts.gd")

signal host_selected(origin: String, host_name: String)
signal packs_requested

const Discovery = preload("res://shell/net/discovery.gd")
const HostOrigin = preload("res://shell/net/host_origin.gd")
const SavedHosts = preload("res://shell/net/saved_hosts.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const ScreenLayout = preload("screen_layout.gd")
const SwitchDrawing = preload("switch_drawing.gd")
const ForgetIcon = preload("icons/close.svg")
const ConnectingView = preload("connecting_view.gd")
const Prompt = preload("confirm_dialog.gd")
const ScanScreen = preload("scan_screen.gd")
const Resolver = preload("res://shell/scan/resolver.gd")
static var UNENCRYPTED := Texts.t("hosts.unencrypted")

var layered: bool = false
var mobile_controls := OS.has_feature("mobile")
var edge_settings := OS.has_feature("mobile") and not OS.has_feature("android")
var saved_hosts: SavedHosts
## Hosts heard without a probe, or null. Whoever owns the listener starts and stops it.
var announcements: Discovery.Announcements
var settings: PlayerSettings
var gamepad := ConnectingView.Gamepad.new()
## The layered address box reads every form of join link a scanned code can hold. Not in a browser.
var native := not OS.has_feature("web")
## For a typed or pasted local name. Tests replace it before the screen is ready.
var resolver := Resolver.new()
## The other addresses that the chosen link lists. Set only while `host_selected` is emitted.
var selected_others: Array[String] = []
## The identifiers that the hosts found gave for the chosen address and the others listed,
## by origin. Set only while `host_selected` is emitted.
var selected_ids: Dictionary[String, String] = {}
## True only while Try again emits host_selected, even for a saved address.
var retrying := false

var _retry_origin := ""
var _retry_name := ""
## The other addresses of the pasted link whose name is being looked up.
var _looking_others: Array[String] = []
## A press that only brought the focused control back into view.
var _revealing := Prompt.Presses.new()
var _discovery: Discovery = Discovery.new()
var _nearby_rows: Dictionary[String, Control] = {}

@onready var _auto_join: CheckButton = %AutoJoin
@onready var _keep_screen_on: CheckButton = %KeepScreenOn
@onready var _area: Control = $SafeArea
@onready var _status: Label = %Status
@onready var _nearby: VBoxContainer = %Nearby
@onready var _saved: VBoxContainer = %Saved
@onready var _player_name: LineEdit = %PlayerName
@onready var _address: LineEdit = %Address
@onready var _margin: MarginContainer = $SafeArea/Margin
@onready var _scroll: ScrollContainer = $SafeArea/Margin/Body/Scroll
@onready var _sections: BoxContainer = %Sections
@onready var _scanner: ScanScreen = %ScanScreen


func _ready() -> void:
	_style()
	add_child(resolver)
	resolver.finished.connect(_on_resolved)
	%ScanCode.pressed.connect(_scan)
	_scanner.found.connect(_on_scanned)
	_scanner.cancelled.connect(_end_scan)
	add_child(_discovery)
	_discovery.host_found.connect(_add_nearby)
	_discovery.host_lost.connect(_remove_nearby)
	_player_name.focus_exited.connect(_save_name)
	# Leaving the field saves the name. The focus moves on rather than away, since
	# Tab and the arrows need a control to start from.
	_player_name.text_submitted.connect(func(_value: String) -> void:
		(_auto_join if layered else _keep_screen_on).grab_focus())
	_auto_join.toggled.connect(func(on: bool) -> void:
		if settings.save_auto_join(on) != OK:
			_status.text = Texts.t("hosts.could_not_save_automatic_join"))
	_address.text_submitted.connect(func(_value: String) -> void: _connect_address())
	%Connect.pressed.connect(_connect_address)
	%RetryHost.pressed.connect(func() -> void:
		retrying = true
		_select(_retry_origin, _retry_name)
		retrying = false)
	%Packs.pressed.connect(_open_packs)
	_keep_screen_on.toggled.connect(_save_keep_screen_on)
	_address.get_parent().resized.connect(_fit_address)
	resized.connect(_fit)
	_fit()


func _input(event: InputEvent) -> void:
	# The scanner is over this screen and reads its own input.
	if _scanner.visible:
		return
	if _revealing.released(self, event, false) or _reveal(event):
		return
	gamepad.take(self, event, _back, _focus_default)


## A or Enter on a control scrolled out of view only brings it back, so nothing
## is done, or forgotten, unseen. The next press acts.
func _reveal(event: InputEvent) -> bool:
	var focused: Control = get_viewport().gui_get_focus_owner()
	if not is_visible_in_tree() or focused == null or not _scroll.is_ancestor_of(focused) or _focus_in_view():
		return false
	var accepts: bool = Prompt.is_accept(event)
	# Space presses a button, and is only text in a field.
	if focused is LineEdit and event is InputEventKey:
		accepts = event.is_action_pressed(&"ui_text_submit", true)
	if accepts:
		_revealing.use(self, event)
		_scroll.ensure_control_visible(focused)
	return accepts


## Back does nothing on this screen, except to end typing.
func _back() -> void:
	var focused: Control = get_viewport().gui_get_focus_owner()
	if focused is LineEdit:
		(focused as LineEdit).unedit()


## The first host, or else the way to enter one: the scanner where there is one. A
## focused text field would open a phone's keyboard, so a phone starts on a button.
func _default_focus() -> Control:
	for list: VBoxContainer in ([_saved, _nearby] if layered else [_nearby, _saved]):
		for row: Node in list.get_children():
			if row is HBoxContainer:
				return row.get_child(0) as Control
	if %ScanCode.visible:
		return %ScanCode as Control
	return %Connect as Control if mobile_controls else _address as Control


func _focus_default() -> void:
	_default_focus().grab_focus()


## For a row made in this frame: it is not laid out yet, so a scroll made for it
## now would go astray. The scroll follows once it is.
func _focus_new(control: Control) -> void:
	_scroll.follow_focus = false
	control.grab_focus()
	_scroll.follow_focus = true
	_follow_focus()


func _notification(what: int) -> void:
	# A screen freed before it entered the tree never took this as a child.
	if what == NOTIFICATION_PREDELETE and resolver.get_parent() == null:
		resolver.free()
	if what in Prompt.AWAY:
		gamepad.presses.clear()
		_revealing.clear()
	if not is_node_ready() or not is_visible_in_tree():
		return
	if what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()
	elif what == NOTIFICATION_WM_CLOSE_REQUEST:
		_save_name()


func present(reason: String) -> void:
	%RetryHost.hide()
	var returned: bool = not reason.is_empty()
	%Packs.visible = not layered
	_address.placeholder_text = Texts.t("hosts.address_example") if layered else Texts.t("hosts.host_or_host_port")
	_fit_address()
	if layered and %Player.get_parent() != %Lists:
		# The pack screen keeps its original form. Sessions put the name and
		# remembered hosts first, with discovery below manual entry.
		%Player.reparent(%Lists, false)
		%Lists.move_child(%Player, 0)
		%Lists.add_theme_constant_override("separation", _size("space_2"))
		_nearby.reparent(%Form, false)
		# The return message scrolls into view above the focused Connect button.
		%Form.move_child(_status, 0)
		%Form.move_child(%ScanCode, 2)
		%Form.move_child(%RetryHost, 1)
		%NoNearby.hide()
		%NoSaved.hide()
		_nearby.visible = not _nearby_rows.is_empty()
	_keep_screen_on.get_parent().visible = not layered
	_auto_join.visible = layered
	_leave_tasks()
	%ScanCode.visible = _scanner.available
	# One main button on a screen.
	%Connect.theme_type_variation = &"" if %ScanCode.visible else &"CouchMainButton"
	show()
	_fit()
	_status.text = ScreenLayout.display_text(reason)
	refresh_settings()
	_keep_screen_on.set_pressed_no_signal(settings.keep_screen_on)
	_refresh_saved()
	_discovery.announcements = announcements
	_discovery.start()
	_scroll.scroll_vertical = 0
	# A message is read beside Connect; a host further down would scroll it away.
	var first := _default_focus()
	_focus_new(%Connect as Control if returned and first != %ScanCode else first)


func offer_retry(origin: String, host_name: String) -> void:
	_retry_origin = origin
	_retry_name = host_name
	%RetryHost.show()
	_focus_new(%RetryHost)


func refresh_settings() -> void:
	_player_name.text = settings.session_name if layered else settings.player_name
	_auto_join.set_pressed_no_signal(settings.auto_join)
	if layered:
		%Lists.visible = not settings.session_name.is_empty() or not saved_hosts.list().is_empty()


func dismiss() -> void:
	_discovery.stop()
	_leave_tasks()
	# Hidden first, so that removing the rows moves no focus.
	hide()
	for origin: String in _nearby_rows.keys():
		_remove_nearby(origin)


## Ends a scan and a name lookup, so that neither connects later.
func _leave_tasks() -> void:
	resolver.cancel()
	if _scanner.visible:
		_scanner.close()
		_cover(false)


func _scan() -> void:
	resolver.cancel()
	_save_name()
	_status.text = ""
	_cover(true)
	_scanner.open()


## While the scanner is over this screen, nothing here takes focus.
func _cover(covered: bool) -> void:
	_area.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED if covered \
		else Control.FOCUS_BEHAVIOR_INHERITED


func _end_scan() -> void:
	_cover(false)
	_focus_new(%ScanCode as Control)


func _on_scanned(origin: String, others: Array[String]) -> void:
	_end_scan()
	_select(origin, origin, others)


func _on_resolved(origin: String) -> void:
	if origin.is_empty():
		_status.text = ScanScreen.NOT_FOUND
		return
	_address.text = origin
	_select(origin, origin, _looking_others)


## Keep both address examples visible when the translated action needs more room.
func _fit_address() -> void:
	var row := _address.get_parent() as BoxContainer
	var needed: float = _hint_width() + row.get_theme_constant("separation") + %Connect.get_combined_minimum_size().x
	row.vertical = needed > row.size.x
	# Leave room for the return message above the focused button at large text sizes.
	%Form.add_theme_constant_override("separation", _size("space_2" if row.vertical else "space_3"))


func _hint_width() -> float:
	var hint := _address.get_theme_font("font").get_string_size(_address.placeholder_text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, _address.get_theme_font_size("font_size"))
	return hint.x + _address.get_theme_stylebox("normal").get_minimum_size().x


func _fit() -> void:
	ScreenLayout.fit_phone(self, _area)
	_arrange()


## The theme gives colours and text sizes; the lengths it has no style for are set here.
func _style() -> void:
	$Background.color = get_theme_color("ground", "Couch")
	$SafeArea/Margin/Body.add_theme_constant_override("separation", _size("space_2"))
	for box: BoxContainer in [%Form, %Lists]:
		box.add_theme_constant_override("separation", _size("space_3"))
	for box: BoxContainer in [%Manual, _nearby, _saved, %Manual.get_node("Entry"),
			%Player, _keep_screen_on.get_parent()]:
		box.add_theme_constant_override("separation", _size("space_2"))
	for control: Control in [_address, %ScanCode, %Connect, %RetryHost, _player_name, _keep_screen_on, %Packs, _auto_join]:
		control.custom_minimum_size.y = _size("touch")
	var switch_drawing := SwitchDrawing.new()
	switch_drawing.apply(_keep_screen_on)
	switch_drawing.apply_in_form(_auto_join, %Identity)


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


## A wide screen has the hosts left of the form. A tall one, or one too small for
## two columns at this text size, has the form above them.
func _arrange() -> void:
	var side: int = maxi(_size("space_4"), ceili((_area.size.x - _size("hosts_width")) / 2.0))
	var bar: float = _scroll.get_v_scroll_bar().get_combined_minimum_size().x
	var column: float = (_area.size.x - side * 2 - bar - _size("space_6")) / 2
	var wide: bool = _area.size.x > _area.size.y and column >= _column_width()
	_sections.vertical = not wide
	_sections.move_child(%Form, 1 if layered or wide else 0)
	_sections.add_theme_constant_override("separation", _size("space_6" if wide else "space_4"))
	for margin: String in ["margin_left", "margin_right"]:
		_margin.add_theme_constant_override(margin, side)
	for margin: String in ["margin_top", "margin_bottom"]:
		_margin.add_theme_constant_override(margin, _size("space_3"))
	_follow_focus()


## A column holds the form's controls whole, and a host row with its warning on one line.
func _column_width() -> float:
	var warning: float = get_theme_font("font", "CouchMutedLabel").get_string_size(UNENCRYPTED,
		HORIZONTAL_ALIGNMENT_LEFT, -1, get_theme_font_size("font_size", "CouchMutedLabel")).x
	return maxf(maxf(_hint_width(), %Form.get_combined_minimum_size().x),
		warning + _size("space_3") * 2 + _size("space_2") + _size("touch"))


## The focused control may have moved out of view. The containers settle in the next frame.
func _follow_focus() -> void:
	if is_inside_tree() and not get_tree().process_frame.is_connected(_show_focus):
		get_tree().process_frame.connect(_show_focus, CONNECT_ONE_SHOT)


func _show_focus() -> void:
	# The screen may have left the tree since this was asked for.
	if not is_inside_tree():
		return
	var focused: Control = get_viewport().gui_get_focus_owner()
	if focused != null and _scroll.is_ancestor_of(focused):
		_scroll.ensure_control_visible(focused)


## A row that comes or goes keeps a focused control in view, unless it was scrolled away.
func _focus_in_view() -> bool:
	var focused: Control = get_viewport().gui_get_focus_owner()
	# The scroll moves by whole units, so a row it showed can miss by one, scaled.
	return focused != null and _scroll.is_ancestor_of(focused) \
		and _scroll.get_global_rect().grow(_area.scale.y + 1).encloses(focused.get_global_rect())


func _add_nearby(info: Dictionary) -> void:
	if layered and (not info.origin.begins_with("http://") or HostOrigin.session_origin(info.origin).is_empty()):
		return
	var host_name: String = info.name if info.name is String else ""
	_nearby_rows[info.origin] = _add_host(_nearby, info.origin, host_name, false)
	_nearby.show()
	%NoNearby.hide()
	if _focus_in_view():
		_follow_focus()


func _remove_nearby(origin: String) -> void:
	if not _nearby_rows.has(origin):
		return
	var row: Control = _nearby_rows[origin]
	var focused: Control = get_viewport().gui_get_focus_owner()
	var held: bool = focused != null and row.is_ancestor_of(focused)
	var follow: bool = held or _focus_in_view()
	var index: int = row.get_index()
	_nearby_rows.erase(origin)
	_nearby.remove_child(row)
	row.queue_free()
	_nearby.visible = not layered or not _nearby_rows.is_empty()
	%NoNearby.visible = not layered and _nearby_rows.is_empty()
	if held:
		var other: Node = _nearby.get_child(mini(index, _nearby.get_child_count() - 1))
		var next: Control = other.get_child(0) as Control if other is HBoxContainer else _default_focus()
		next.grab_focus()
	if follow:
		_follow_focus()


func _refresh_saved() -> void:
	for row: Node in _saved.get_children():
		if row is HBoxContainer:
			_saved.remove_child(row)
			row.queue_free()
	var entries: Array[Dictionary] = saved_hosts.list()
	_saved.visible = not layered or not entries.is_empty()
	%NoSaved.visible = not layered and entries.is_empty()
	if layered:
		%Lists.visible = not settings.session_name.is_empty() or not entries.is_empty()
	for entry: Dictionary in entries:
		_add_host(_saved, entry.origin, entry.name, true)


func _add_host(list: VBoxContainer, origin: String, host_name: String, can_forget: bool) -> Control:
	var row := HBoxContainer.new()
	var choose := Button.new()
	var address: String = ScreenLayout.display_text(origin)
	var title: String = ScreenLayout.display_text(host_name).strip_edges()
	var show_title: bool = not title.is_empty() and title != address
	choose.theme_type_variation = &"CouchRailButton"
	choose.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	choose.accessibility_name = Texts.t("accessibility.list", {"first": title, "second": address}) if show_title \
			else address
	choose.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	choose.pressed.connect(_select.bind(origin, host_name))
	row.add_child(choose)
	var lines := _add_lines(choose)
	if show_title:
		_add_line(lines, title, &"")
	_add_line(lines, address, &"CouchMutedLabel" if show_title else &"")
	if layered and origin.begins_with("http://"):
		var warning := _add_line(lines, UNENCRYPTED, &"CouchMutedLabel")
		# The warning is never cut short.
		warning.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		warning.add_theme_color_override("font_color", get_theme_color("all_seats", "Couch"))
	if can_forget:
		var forget := Button.new()
		forget.theme_type_variation = &"CouchArrowButton"
		forget.icon = ForgetIcon
		for state: String in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
			forget.add_theme_color_override("icon_%s_color" % state, get_theme_color("muted", "Couch"))
		forget.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		forget.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		forget.accessibility_name = Texts.t("hosts.forget", {"address": address})
		forget.custom_minimum_size = Vector2(_size("touch"), _size("touch"))
		forget.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		forget.pressed.connect(_forget.bind(origin))
		row.add_child(forget)
	row.draw.connect(_draw_divider.bind(row))
	list.add_child(row)
	return row


## A button does not size itself to its children, so it follows the height of its lines.
func _add_lines(button: Button) -> VBoxContainer:
	var lines := VBoxContainer.new()
	lines.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lines.alignment = BoxContainer.ALIGNMENT_CENTER
	lines.add_theme_constant_override("separation", 0)
	button.add_child(lines)
	lines.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	lines.offset_left = _size("space_3")
	lines.offset_right = -_size("space_3")
	lines.minimum_size_changed.connect(_fit_row.bind(button, lines))
	return lines


func _fit_row(button: Button, lines: VBoxContainer) -> void:
	button.custom_minimum_size.y = maxf(_size("host_row"),
		lines.get_combined_minimum_size().y + _size("space_2") * 2)


## One line that ends in an ellipsis, however long the text a host sends.
func _add_line(lines: VBoxContainer, value: String, variation: StringName) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	label.theme_type_variation = variation
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.text = value
	lines.add_child(label)
	_fit_row(lines.get_parent() as Button, lines)
	return label


func _draw_divider(row: Control) -> void:
	row.draw_line(Vector2(0, row.size.y), row.size, get_theme_color("line", "Couch"), _size("hairline"))


func _forget(origin: String) -> void:
	# Forget removes the focused button with its row: the focus goes to the row that takes its place.
	var focused: Control = get_viewport().gui_get_focus_owner()
	var index: int = -1
	if focused != null and _saved.is_ancestor_of(focused):
		index = focused.get_parent().get_index()
	saved_hosts.forget(origin)
	_refresh_saved()
	if index < 0:
		return
	var row: Node = _saved.get_child(mini(index, _saved.get_child_count() - 1))
	var next: Control = row.get_child(0) as Control if row is HBoxContainer else %Connect as Control
	_focus_new(next)


func _connect_address() -> void:
	resolver.cancel()
	var entered := _address.text.strip_edges()
	# Only a link: a name typed by itself is looked up below.
	var link := native and layered and entered.contains("://")
	var target: Dictionary = HostOrigin.scanned_address(entered) if link else {}
	if target.has("resolve"):
		_status.text = ScanScreen.LOOKING
		_looking_others = HostOrigin.listed_others(target)
		resolver.start(target.resolve, target.port)
		return
	var address := HostOrigin.entered_address(entered) if layered else entered
	var origin: String = HostOrigin.session_origin(address) if layered else HostOrigin.from_address(address)
	# A join link that the box's own reading does not know.
	if origin.is_empty() and target.has("origin"):
		origin = target.origin
		address = origin
	# A name typed by itself, or left by a link's `#host=`, is looked up too.
	if origin.is_empty() and native and layered:
		var typed: Dictionary = HostOrigin.typed_address(address)
		if typed.has("resolve"):
			_status.text = ScanScreen.LOOKING
			_looking_others = []
			resolver.start(typed.resolve, typed.port)
			return
	if origin.is_empty():
		_status.text = Texts.t("hosts.invalid_address_or_name") if layered else Texts.t("hosts.enter_a_host_or_host_port")
		return
	# An accepted join link gives way to the host it named.
	if address != entered:
		_address.text = origin
	var listed: Array[String] = []
	if target.get("origin") == origin:
		listed = HostOrigin.listed_others(target)
	_select(origin, origin, listed)


func _select(origin: String, host_name: String, others: Array[String] = []) -> void:
	_save_name()
	var name: String = host_name if not ScreenLayout.display_text(host_name).strip_edges().is_empty() else origin
	selected_others = others
	selected_ids = {}
	for address: String in [origin] + others:
		var id := _discovery.id_of(address)
		if not id.is_empty():
			selected_ids[address] = id
	host_selected.emit(origin, name)
	selected_others = []
	selected_ids = {}


func _save_name() -> void:
	if settings == null:
		return
	var result := settings.save_session_name(_player_name.text) if layered else settings.save_name(_player_name.text)
	if result != OK:
		_status.text = Texts.t("hosts.could_not_save_your_name")
		return
	_player_name.text = settings.session_name if layered else settings.player_name


func _open_packs() -> void:
	_save_name()
	packs_requested.emit()


func _save_keep_screen_on(on: bool) -> void:
	if settings.save_keep_screen_on(on) != OK:
		_keep_screen_on.set_pressed_no_signal(settings.keep_screen_on)
		_status.text = Texts.t("hosts.could_not_save_the_screen_setting")


func _enter_tree() -> void:
	Texts.localize_scene(self)
