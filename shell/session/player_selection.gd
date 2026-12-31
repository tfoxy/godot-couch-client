extends ColorRect
## Ask for a name or share a listed player’s screen.

const Texts = preload("res://shell/ui/texts.gd")

signal join(player_id: String)
signal retry
signal cancelled
## The list that the screen waited for, or its failure, is on screen.
signal loaded

const Host = preload("host.gd")
const Rows = preload("player_rows.gd")
const Settings = preload("res://shell/storage/player_settings.gd")
const ConnectingView = preload("res://shell/ui/connecting_view.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")
const SwitchDrawing = preload("res://shell/ui/switch_drawing.gd")

var gamepad := ConnectingView.Gamepad.new()
var _revealing := ConnectingView.Prompt.Presses.new()
var _settings: Settings
var _host: Host
var _draft: Settings.JoinDraft
var _listed := false
var _players: Dictionary[String, Dictionary] = {}
var _next_offer := 0
var _next_list := 0
var _last_request := 0
var _epoch := 0
var _loading := false
var _first := false
var _pending := {}
var _notice := ""
## Not on screen until the first list is there.
var _awaiting := false
var _access := false
@onready var rows: Rows = %Rows
@onready var player: LineEdit = %PlayerName
@onready var automatic: CheckButton = %AutoJoin
@onready var _scroll: ScrollContainer = $SafeArea/Scroll


func _ready() -> void:
	color = get_theme_color("ground", "Couch")
	%LocalWarning.add_theme_color_override("font_color", get_theme_color("all_seats", "Couch"))
	var gap := get_theme_constant("space_3", "Couch")
	for side: String in ["left", "top", "right", "bottom"]:
		%Margin.add_theme_constant_override("margin_" + side, gap)
	%Form.add_theme_constant_override("separation", gap)
	for side: String in ["h_separation", "v_separation"]:
		%Header.add_theme_constant_override(side, get_theme_constant("space_2", "Couch"))
	%NameField.add_theme_constant_override("separation", get_theme_constant("space_2", "Couch"))
	for control: Control in [player, automatic, %Join, %Cancel, %Retry, %OtherPage]:
		control.custom_minimum_size.y = get_theme_constant("touch", "Couch")
	SwitchDrawing.new().apply_in_form(automatic, %Identity)
	%ListHeading.add_theme_constant_override("margin_top", get_theme_constant("space_6", "Couch") - gap)
	rows.add_theme_constant_override("separation", get_theme_constant("space_4", "Couch"))
	rows.picked.connect(_pick)
	hidden.connect(_hidden)
	%OtherPage.pressed.connect(func() -> void: _host.open_other_page())
	%Retry.pressed.connect(_retry)
	player.max_length = Settings.SESSION_NAME_BYTES
	player.text_changed.connect(_edited)
	player.text_submitted.connect(func(_value: String) -> void: _submit())
	%Join.pressed.connect(_submit)
	%Cancel.pressed.connect(cancelled.emit)
	resized.connect(_fit)


func _open(settings: Settings, host: Host, notice: String, awaiting := false) -> void:
	_awaiting = awaiting
	_access = false
	_settings = settings
	if _host != host:
		_draft = Settings.JoinDraft.new()
		_draft.player_name = settings.session_name
		_draft.auto_join = settings.auto_join
	_host = host
	%LocalWarning.visible = not host.is_secure()
	# Beside the title while its words fit there, else on a line of its own.
	%LocalWarning.custom_minimum_size.x = Layout.longest_word(%LocalWarning, %LocalWarning.text)
	%Title.size_flags_horizontal = SIZE_FILL if %LocalWarning.visible else SIZE_EXPAND_FILL
	%Retry.hide()
	%OtherPage.hide()
	_message(notice)
	refresh_settings()
	if awaiting:
		hide()
	else:
		_appear()


func _appear() -> void:
	_awaiting = false
	show()
	_fit()
	_scroll.scroll_vertical = 0


## Hides the screen, also while it still waits for its first list.
func dismiss() -> void:
	if _awaiting:
		_awaiting = false
		_hidden()
	hide()


## The screen is chosen and stays away until its first list is there.
func is_awaiting() -> bool:
	return _awaiting


## The host refused because it shares no screen yet, and the screen asks again by itself.
func waits_for_access() -> bool:
	return _access


func refresh_settings() -> void:
	if _draft == null:
		return
	player.text = _draft.player_name
	automatic.set_pressed_no_signal(_draft.auto_join)
	_edited(player.text)


## A failed list hides the controls. Their values still belong to this choice.
func settings_draft() -> Settings.JoinDraft:
	if _draft != null and is_processing_input():
		_draft.player_name = player.text
		_draft.auto_join = automatic.button_pressed
	return _draft


func discard_draft() -> void:
	_draft = null
	_host = null


## With `awaiting` the screen appears only once its list is there.
func present(settings: Settings, host: Host, listed: bool, notice: String, resuming := false,
		awaiting := false) -> void:
	_open(settings, host, notice, awaiting and listed)
	_notice = notice
	_listed = listed
	_first = not resuming
	%Title.text = Texts.t("join.title") if listed else Texts.t("join.name")
	_form(not listed, not listed)
	focus_default()
	if listed:
		_message(Texts.t("join.loading_players") if notice.is_empty() else notice)
		_refresh()


## An unavailable offer has no generation. Try again needs a fresh offer.
func refused(settings: Settings, host: Host, code: String, text: String) -> void:
	_open(settings, host, text)
	%Title.text = Texts.t("join.cannot_join")
	_form(false, false)
	%Retry.visible = code == "picture-unsupported"
	%OtherPage.visible = %Retry.visible and not host.other_page.is_empty()
	_access = code == "access-off"
	if code == "access-off":
		_next_offer = Time.get_ticks_msec() + 2000
	focus_default()


func _form(names: bool, choices: bool) -> void:
	player.visible = names
	%NameField.visible = names
	%Prompt.visible = names and not _players.is_empty()
	%Join.visible = names
	automatic.visible = choices
	%Rows.visible = choices and not _players.is_empty()
	%ListHeading.visible = names and rows.visible
	%Identity.visible = choices
	# Tree order also drives keyboard navigation. Cancel follows Join or the last player.
	if names:
		%Form.move_child(%Identity, %Retry.get_index() + 1)
		%Form.move_child(%Footer, %Identity.get_index() + 1)
	else:
		%Form.move_child(%Identity, -1)
		%Form.move_child(%Footer, -2)
	var gap := get_theme_constant("space_4", "Couch")
	if not names and rows.visible:
		gap = 2 * rows.get_theme_constant("separation")
	%Footer.add_theme_constant_override("margin_top", gap - %Form.get_theme_constant("separation"))


func _message(text: String) -> void:
	%Message.text = Layout.display_text(text)
	%Message.visible = not text.is_empty()


func _process(_delta: float) -> void:
	if not visible or not is_processing_input():
		return
	var now := Time.get_ticks_msec()
	if _next_offer > 0 and now >= _next_offer:
		_next_offer = 0
		retry.emit()
	elif _next_list > 0 and now >= _next_list:
		_refresh()


func _retry() -> void:
	if not _listed:
		retry.emit()
		return
	%Retry.hide()
	_message(Texts.t("join.loading_players"))
	focus_default()
	_next_list = maxi(_last_request + 1000, 1)


func _refresh() -> void:
	_next_list = 0
	_last_request = Time.get_ticks_msec()
	_loading = true
	var epoch := _epoch
	var snapshot := await _host.players()
	# A response that would join or take focus waits until Settings closes.
	while epoch == _epoch and not is_processing_input():
		await get_tree().process_frame
	if epoch != _epoch:
		return
	_loading = false
	if not snapshot.get("ok", false):
		_pending = {}
		_players.clear()
		rows.clear()
		_form(false, false)
		_message(snapshot.text)
		%Retry.show()
		_reveal_list()
		focus_default()
		return
	_next_list = _last_request + 1000
	var initial := _first
	var restoring := not automatic.visible
	_first = false
	var empty: bool = snapshot.players.is_empty()
	if initial and empty and _notice.is_empty() and not _settings.session_name.is_empty():
		join.emit("")
		return
	_reveal_list()
	var focus := get_viewport().gui_get_focus_owner()
	var in_view := focus != null and _scroll.is_ancestor_of(focus) and _in_view(focus)
	_players.clear()
	for item: Dictionary in snapshot.players:
		_players[item.id] = item
	rows.display(_host, snapshot.players)
	_form(empty or snapshot.nameEntry, true)
	%Title.text = Texts.t("join.name") if empty else Texts.t("join.title")
	if restoring:
		_message(_notice)
	if restoring or get_viewport().gui_get_focus_owner() == null:
		focus_default()
	elif in_view and not get_tree().process_frame.is_connected(_follow_focus):
		get_tree().process_frame.connect(_follow_focus.bind(focus), CONNECT_ONE_SHOT)
	if not _pending.is_empty():
		var picked := _pending
		_pending = {}
		if _players.has(picked.id):
			_pick(picked.id)
		else:
			_join_row(picked.name, "")


func _reveal_list() -> void:
	if _awaiting:
		_appear()
		loaded.emit()


func _in_view(control: Control) -> bool:
	# Scrolling rounds to whole units before the phone scale is applied.
	return _scroll.get_global_rect().grow($SafeArea.scale.y + 1).encloses(control.get_global_rect())


func _follow_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree() and control.has_focus() and not _in_view(control):
		_scroll.ensure_control_visible(control)


func _pick(id: String) -> void:
	if not visible or not is_processing_input() or not _players.has(id) or not _players[id].joinable:
		return
	if _loading:
		# Keep the name in case the in-flight list no longer includes this ID.
		_pending = _players[id]
	else:
		_join_row(_players[id].name, id)


func _join_row(player_name: String, id: String) -> void:
	_settings.save_listed_name(player_name)
	_settings.save_auto_join(automatic.button_pressed)
	join.emit(id)


func _hidden() -> void:
	settings_draft()
	_epoch += 1
	_loading = false
	_listed = false
	_pending = {}
	_next_offer = 0
	_next_list = 0
	_players.clear()
	rows.clear()


func _edited(value: String) -> void:
	%Join.disabled = Settings.trim_session_name(value).is_empty()


func focus_default() -> void:
	if _awaiting or not is_processing_input():
		return
	if %Retry.visible:
		%Retry.grab_focus()
	elif player.visible:
		if %Join.disabled:
			player.grab_focus()
		else:
			%Join.grab_focus()
	else:
		for row: Button in rows.get_children():
			if not row.disabled:
				row.grab_focus()
				return
		(automatic if automatic.visible else %Cancel).grab_focus()


func _submit() -> void:
	if not player.is_visible_in_tree() or Settings.trim_session_name(player.text).is_empty():
		return
	_settings.save_session_name(player.text)
	_settings.save_auto_join(automatic.button_pressed)
	join.emit("")


func _fit() -> void:
	Layout.fit_phone(self, $SafeArea)
	%Form.custom_minimum_size.x = minf(get_theme_constant("panel", "Couch"),
			$SafeArea.size.x - get_theme_constant("space_4", "Couch") * 2)


func _notification(what: int) -> void:
	if what in ConnectingView.Prompt.AWAY:
		gamepad.presses.clear()
		_revealing.clear()
	elif is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func _input(event: InputEvent) -> void:
	if _revealing.released(self, event, false):
		return
	if visible and ConnectingView.Prompt.is_accept(event):
		var focus := get_viewport().gui_get_focus_owner()
		if focus != null and _scroll.is_ancestor_of(focus) and not _in_view(focus):
			if not (focus is LineEdit and event is InputEventKey) or event.is_action_pressed(&"ui_text_submit", true):
				_revealing.use(self, event)
				_scroll.ensure_control_visible(focus)
				return
	if gamepad.take(self, event, cancelled.emit, focus_default):
		return
	if visible and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		cancelled.emit()


func _enter_tree() -> void:
	Texts.localize_scene(self)
