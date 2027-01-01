extends Control
## The session panel. On a wide screen it is on the right with a rail of pages;
## on a tall one it is a sheet with tabs. Sizes and colours come from the theme.

const Texts = preload("res://shell/ui/texts.gd")

signal leave
signal resume
signal change_rate(rate: int)
signal change_picture_resolution(value: float)
signal change_moving_effects(on: bool)
signal change_moving_particles(on: bool)
signal change_moving_background(on: bool)
signal change_sound(on: bool)
signal change_sound_volume(percent: int)

const Layout = preload("res://shell/ui/screen_layout.gd")
const Attempt = preload("attempt.gd")
const Kinds = preload("setting_kinds.gd")
const Fields = preload("profile_fields.gd")
const Sound = preload("sound.gd")
const Memory = preload("panel_memory.gd")
const Dialog = preload("res://shell/ui/confirm_dialog.tscn")
const Prompt = preload("res://shell/ui/confirm_dialog.gd")
const DIRECTIONS := {
	&"ui_left": Vector2i.LEFT,
	&"ui_right": Vector2i.RIGHT,
	&"ui_up": Vector2i.UP,
	&"ui_down": Vector2i.DOWN,
}
## A stick counts as tilted beyond the first of these, until it is inside the second.
const TILTED := 0.5
const CENTRED := 0.35
## When a change to a setting is in force, as the help strip says it.
static var APPLIES := {
	"live": Texts.t("settings.live"),
	"reconnect": Texts.t("settings.reconnect"),
	"session": Texts.t("settings.next_session"),
}

var confirmation := Dialog.instantiate()
var _device: Fields.PlayerSettings
var _layer_on_open := ""
var _attempt: Attempt
var _pending_edit := {}
## The control the open confirmation is about, and its row, if it has one.
var _asker: Control
var _asker_row: Fields.Row
var _presses := Prompt.Presses.new()
## The row that had the focus when the repeating direction was pressed.
var _held_row: Fields.Row
## The way each stick and trigger is tilted, by gamepad and axis.
var _tilts := {}
var _frames := 0
var _elapsed := 0.0
var _portrait := false
## The page beside a widened rail keeps this many times its text's size in width.
const PAGE_EMS := 20
## The width of the rail of pages; none on a tall screen.
var _rail := 0.0
var _closing := false
var _nav_group := ButtonGroup.new()
var _memory: Memory


func _ready() -> void:
	add_child(confirmation)
	_memory = Memory.new(%ProfileFields, %ProfileScroll)
	add_child(_memory)
	confirmation.confirmed.connect(_confirm)
	confirmation.cancelled.connect(_cancelled)
	%ProfileFields.leave = %Leave
	%ProfileFields.edit.connect(_edit)
	%ProfileFields.choose.connect(_choose)
	%ProfileFields.rate_chosen.connect(_set_rate)
	%ProfileFields.picture_resolution_chosen.connect(change_picture_resolution.emit)
	%ProfileFields.moving_effects_chosen.connect(change_moving_effects.emit)
	%ProfileFields.moving_particles_chosen.connect(change_moving_particles.emit)
	%ProfileFields.moving_background_chosen.connect(change_moving_background.emit)
	%ProfileFields.sound_chosen.connect(change_sound.emit)
	%ProfileFields.sound_volume_chosen.connect(change_sound_volume.emit)
	%ProfileFields.row_selected.connect(_show_help)
	%ProfileFields.page_changed.connect(_page_changed)
	%HelpText.minimum_size_changed.connect(_fit_help)
	%ProfileScroll.resized.connect(_list_resized)
	# A note above the rows moves them down as a shorter list would.
	%Transport.resized.connect(_list_resized)
	%Transport.visibility_changed.connect(_list_resized)
	%Resume.pressed.connect(func() -> void: resume.emit())
	%Close.pressed.connect(func() -> void: resume.emit())
	%Leave.pressed.connect(ask_leave)
	_style()
	resized.connect(_fit)
	set_process(false)


## Spacing and minimum sizes, all from the theme's values.
func _style() -> void:
	var touch := _size("touch")
	for box: BoxContainer in [%Rail, %Main, %Nav, %List, %ProfileFields]:
		box.add_theme_constant_override("separation", 0)
	%Header/Row.add_theme_constant_override("separation", _size("space_3"))
	_margins(%Header, _size("space_3"), 0)
	_margins(%RailResume, _size("space_2"), _size("space_2"))
	_margins(%SheetResume, _size("space_3"), _size("space_2"))
	%Header.custom_minimum_size.y = _size("bar")
	%Close.custom_minimum_size = Vector2(touch, touch)
	%Resume.custom_minimum_size = Vector2(touch, touch)
	%Leave.custom_minimum_size = Vector2(touch, touch)
	var padding := StyleBoxEmpty.new()
	padding.content_margin_left = _size("space_3")
	padding.content_margin_right = _size("space_3")
	padding.content_margin_top = _size("space_2")
	padding.content_margin_bottom = _size("space_2")
	%SharedScreen.add_theme_stylebox_override("normal", padding)
	%Transport.add_theme_stylebox_override("normal", padding)
	%LocalWarning.add_theme_stylebox_override("normal", padding)
	%LocalWarning.add_theme_color_override("font_color", get_theme_color("all_seats", "Couch"))
	%Help/Row.add_theme_constant_override("separation", _size("space_2"))
	%HelpIcon.custom_minimum_size = Vector2(_size("icon_small"), _size("icon_small"))
	%HelpIcon.self_modulate = get_theme_color("muted", "Couch")
	%HelpScroll.custom_minimum_size.y = _two_lines()


func _two_lines() -> float:
	var font: Font = %HelpText.get_theme_font("normal_font")
	return ceilf(font.get_height(%HelpText.get_theme_font_size("normal_font_size")) * 2
			+ %HelpText.get_theme_constant("line_separation"))


## The strip keeps room for two lines, grows with its text to its share of the
## panel, and scrolls beyond that.
func _fit_help() -> void:
	%HelpScroll.custom_minimum_size.y = _strip_height(%HelpText.get_minimum_size().y)


func _strip_height(text_height: float) -> float:
	var chrome: float = %Help.get_theme_stylebox("panel").get_minimum_size().y
	var reserved := _two_lines()
	var most := maxf(reserved, floorf(%Card.size.y * _size("help_share") / 100.0 - chrome))
	return clampf(text_height, reserved, most)


## The strip's height for the row the panel is on, or will open on, at this
## width. Worked out from the font: the strip has not been laid out yet.
func _opening_help_height(width: float) -> float:
	var row: Fields.Row = %ProfileFields.selected
	var focused := get_viewport().gui_get_focus_owner()
	if row == null:
		row = %ProfileFields.opening_row()
		focused = row.focus_target() if row != null else null
	if row == null:
		return _two_lines()
	var font: Font = %HelpText.get_theme_font("normal_font")
	var font_size: int = %HelpText.get_theme_font_size("normal_font_size")
	var text_width: float = width - %Help.get_theme_stylebox("panel").get_minimum_size().x \
			- _size("icon_small") - _size("space_2")
	var height := font.get_multiline_string_size(Texts.sentences(_help_of(row, focused)), HORIZONTAL_ALIGNMENT_LEFT,
			text_width, font_size, -1, TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND
			| TextServer.BREAK_ADAPTIVE).y
	var lines := roundi(height / font.get_height(font_size))
	return _strip_height(ceilf(height + maxi(lines - 1, 0) * %HelpText.get_theme_constant("line_separation")))


## A taller strip or a note above the rows must not leave the selected row below
## the list's edge. The list scrolls only once its scroll bar knows the new size, in the next frame.
func _list_resized() -> void:
	if visible and not get_tree().process_frame.is_connected(_keep_selected_in_view):
		get_tree().process_frame.connect(_keep_selected_in_view, CONNECT_ONE_SHOT)


func _keep_selected_in_view() -> void:
	var row: Fields.Row = %ProfileFields.selected
	if row != null and row.is_visible_in_tree():
		%ProfileScroll.ensure_control_visible(row)


## The strip's two parts for a row: whom it affects, and the rest. None when the
## row has nothing to say.
func _help_of(row: Fields.Row, focused: Control) -> PackedStringArray:
	var about: Dictionary = %ProfileFields.about(row, focused)
	if not Kinds.KINDS.has(about.affects):
		return PackedStringArray()
	var parts := PackedStringArray()
	if not about.help.is_empty():
		parts.append(about.help)
	parts.append(APPLIES.get(about.applies, ""))
	for index: int in parts.size():
		parts[index] = Texts.sentence(parts[index])
	return PackedStringArray([Texts.sentence(Kinds.KINDS[about.affects].name), Texts.sentences(parts)])


## Who the setting affects comes first, in its own colour.
func _show_help(row: Fields.Row) -> void:
	var text := ""
	var help := PackedStringArray()
	if row != null:
		help = _help_of(row, get_viewport().gui_get_focus_owner())
	if not help.is_empty():
		var color := get_theme_color("all_seats" if row.affects == Kinds.ALL_SEATS else "text", "Couch")
		# The host's words are shown as they are, not read as markup.
		text = Texts.sentences(PackedStringArray(["[color=#%s]%s[/color]" % [color.to_html(false), help[0]],
				help[1].replace("[", "[lb]")]))
	%HelpText.text = text
	%HelpIcon.visible = not text.is_empty()
	%HelpScroll.scroll_vertical = 0


## The session page has no help strip, and its buttons stand off the edges.
func _page_changed() -> void:
	var session: bool = %ProfileFields.page == Fields.SESSION
	%Help.visible = not session
	var padding := _size("space_3") if session else 0
	_margins(%ListMargin, padding, padding)
	var gap := _size("space_2") if session else 0
	for box: BoxContainer in [%List, %ProfileFields]:
		box.add_theme_constant_override("separation", gap)


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


func _margins(container: MarginContainer, sides: int, ends: int) -> void:
	for side: String in ["margin_left", "margin_right"]:
		container.add_theme_constant_override(side, sides)
	for side: String in ["margin_top", "margin_bottom"]:
		container.add_theme_constant_override(side, ends)


func _fit() -> void:
	Layout.fit_phone(self, $SafeArea)
	var area: Vector2 = $SafeArea.size
	if not area.x > 0 or not area.y > 0:
		return
	var focused := get_viewport().gui_get_focus_owner()
	# A page button can be replaced by a size change, so it is found by its page.
	var tab := _tab_page(focused)
	_portrait = area.y > area.x
	_arrange_nav()
	var card := Rect2(Vector2.ZERO, area)
	if _portrait:
		card.size.y = area.y * _size("sheet") / 100.0
		card.position.y = area.y - card.size.y
	else:
		var wanted := clampf(area.x * _size("panel_share") / 100.0, _size("panel_min"), _size("panel"))
		card.size.x = minf(wanted, area.x)
		card.position.x = area.x - card.size.x
	%Card.position = card.position
	%Card.size = card.size
	%Rail.visible = not _portrait
	%Rail.position = Vector2.ZERO
	_place_columns()
	_decide()
	_fit_help()
	_place_picture()
	if not tab.is_empty():
		_focus_tab(tab)
	elif focused != null and is_ancestor_of(focused) and focused.is_visible_in_tree() and not focused.has_focus():
		focused.grab_focus()


## The rail and the page beside it.
func _place_columns() -> void:
	var card := Rect2(%Card.position, %Card.size)
	_rail = 0.0 if _portrait else _rail_width()
	%Rail.size = Vector2(_rail, card.size.y)
	%Main.position = Vector2(_rail, 0)
	%Main.size = Vector2(card.size.x - _rail, card.size.y)
	_place_backdrops(card, _rail)


## The rail widens to the longest word of its names, which differs by language,
## but only into width that the page's rows can spare. A name breaks only at a
## space; where enlarged text leaves no width, a long word wraps inside.
func _rail_width() -> float:
	var width := float(_size("rail"))
	var buttons: Array[Node] = %Nav.get_children()
	buttons.append(%Resume)
	for button: Button in buttons:
		var needed: float = Layout.longest_spaced_word(button, button.text) \
				+ button.get_theme_stylebox("normal").get_minimum_size().x
		if button.icon != null and button.icon_alignment != HORIZONTAL_ALIGNMENT_CENTER:
			var limit := button.get_theme_constant("icon_max_width")
			needed += (minf(limit, button.icon.get_width()) if limit > 0 else float(button.icon.get_width())) \
					+ button.get_theme_constant("h_separation")
		# The names share the rail with their scroll bar, Resume with its margins.
		needed += 2.0 * _size("space_2") if button == %Resume \
				else %NavScroll.get_v_scroll_bar().get_combined_minimum_size().x
		width = maxf(width, needed)
	var spare: float = floorf(%Card.size.x - PAGE_EMS * get_theme_default_font_size())
	return clampf(ceilf(width), _size("rail"), maxf(_size("rail"), spare))


## The backgrounds reach the screen's edges; the contents stay in the safe area.
func _place_backdrops(card: Rect2, rail: float) -> void:
	var layout_scale: Vector2 = $SafeArea.scale
	var origin: Vector2 = $SafeArea.position + card.position * layout_scale
	if _portrait:
		origin.x = 0
	else:
		origin.y = 0
	%Backdrop.theme_type_variation = &"CouchSheet" if _portrait else &""
	for backdrop: Control in [%Backdrop, %RailBackdrop]:
		backdrop.scale = layout_scale
		backdrop.position = origin
	%Backdrop.size = (size - origin) / layout_scale
	%RailBackdrop.visible = not _portrait
	%RailBackdrop.size = Vector2(rail, size.y / layout_scale.y)


## The pages are a column on the rail, or a row of tabs on the sheet, and the
## resume button is at the bottom of either.
func _arrange_nav() -> void:
	var nav_parent: Node = %Main if _portrait else %Rail
	if %NavScroll.get_parent() != nav_parent:
		%NavScroll.reparent(nav_parent, false)
		nav_parent.move_child(%NavScroll, 1 if _portrait else 0)
	var resume_parent: Node = %SheetResume if _portrait else %RailResume
	if %Resume.get_parent() != resume_parent:
		%Resume.reparent(resume_parent, false)
	%SheetResume.visible = _portrait
	%Close.visible = _portrait
	%NavScroll.size_flags_vertical = Control.SIZE_FILL if _portrait else Control.SIZE_EXPAND_FILL
	%NavScroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER if _portrait \
			else ScrollContainer.SCROLL_MODE_DISABLED
	%NavScroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED if _portrait \
			else ScrollContainer.SCROLL_MODE_AUTO
	%Nav.vertical = not _portrait
	for button: Button in %Nav.get_children():
		_style_tab(button)


## Chooses between one settings page and a page for each group.
func _decide() -> void:
	if _attempt == null and _device == null:
		return
	var height: float = %Main.size.y - %Header.get_combined_minimum_size().y \
			- %Help.get_theme_stylebox("panel").get_minimum_size().y - _opening_help_height(%Main.size.x)
	for line: Label in [%SharedScreen, %Transport, %Banner, %LocalWarning]:
		if line.visible:
			height -= _line_height(line, %Main.size.x)
	if _portrait:
		height -= %NavScroll.get_combined_minimum_size().y + %SheetResume.get_combined_minimum_size().y
	%ProfileFields.decide(%Main.size.x, height)
	_sync_nav()


## Worked out from the font: a wrapping label has no height before its layout.
func _line_height(line: Label, width: float) -> float:
	var style: StyleBox = line.get_theme_stylebox("normal")
	var font: Font = line.get_theme_font("font")
	return font.get_multiline_string_size(line.text, HORIZONTAL_ALIGNMENT_LEFT,
			width - style.get_minimum_size().x, line.get_theme_font_size("font_size")).y \
			+ style.get_minimum_size().y


## Control of the host: a seat change waiting for its result holds it back too.
func _host_allowed() -> bool:
	return _attempt.allowed and _attempt._seat_request < 0


func open(attempt: Attempt, device: Fields.PlayerSettings = null, local := false,
		draft: Fields.PlayerSettings.JoinDraft = null, host: Attempt.Host = null) -> void:
	_attempt = attempt
	_device = device
	_layer_on_open = device.preferred_layer() if device != null else ""
	%LocalWarning.visible = local
	%Resume.text = Texts.t("common.close") if attempt == null else Texts.t("settings.resume")
	%Resume.accessibility_name = %Resume.text
	%Fps.visible = attempt != null
	if attempt == null:
		%HelpText.text = ""
		%Access.text = Texts.t("settings.title")
		%SharedScreen.hide()
		%Banner.hide()
		%Transport.hide()
	var kept := _memory.open(attempt, Sound.can_play(), device, _other_page(host))
	%ProfileFields.join_draft = draft
	show()
	refresh()
	_fit()
	set_process(true)
	%ProfileFields.show_page(_memory.page())
	_sync_nav()
	_show_help(%ProfileFields.selected)
	if kept:
		_return_to_place()
	else:
		%ProfileScroll.scroll_vertical = 0
		_focus_page(%ProfileFields.selected)
		# New rows have no places, and the list no length to scroll, before their first layout.
		if _memory.has_place() and not get_tree().process_frame.is_connected(_return_to_place):
			get_tree().process_frame.connect(_return_to_place, CONNECT_ONE_SHOT)
	if attempt == null:
		return
	if is_instance_valid(attempt.image):
		attempt.image.resized.connect(_place_picture, CONNECT_DEFERRED)
	%Fps.text = Texts.t("metrics.measuring")
	_frames = 0
	_elapsed = 0
	attempt.view._start_frame_metrics(_frame)


func _other_page(host: Attempt.Host) -> Callable:
	return host.open_other_page if host != null and not host.other_page.is_empty() else Callable()


func refresh_other_page(host: Attempt.Host) -> void:
	if %ProfileFields.set_other_page(_other_page(host)) and visible:
		_decide()


func show_page(id: String) -> void:
	%ProfileFields.show_page(id)
	%ProfileScroll.scroll_vertical = 0
	_sync_nav()


## The list as the player left it, with the focus on something in view.
func _return_to_place() -> void:
	if not visible:
		return
	if not _memory.knows_scroll(size):
		_focus_page(%ProfileFields.selected)
		_list_resized()
		return
	var target := _memory.target()
	if target == null:
		_focus_page()
	else:
		target.grab_focus()
	_memory.scroll_back()


## `first`, the page's first row that can be used, or Resume when it has none.
## Leave is never given the focus without being asked for.
func _focus_page(first: Fields.Row = null) -> void:
	if %ProfileFields.page == Fields.SESSION:
		var buttons: Array[Control] = %ProfileFields.session_targets()
		(buttons[0] if not buttons.is_empty() else %Resume as Control).grab_focus()
		return
	var rows: Array[Fields.Row] = %ProfileFields.page_rows()
	if first in rows:
		rows.push_front(first)
	for row: Fields.Row in rows:
		var target := row.focus_target()
		if target != null:
			%ProfileFields.select(row)
			target.grab_focus()
			return
	%Resume.grab_focus()


## While the panel is open the keys and the gamepad work it, and nothing of a
## press that did reaches the game.
func _input(event: InputEvent) -> void:
	# The dialog has the input while it is open.
	var listening: bool = visible and not confirmation.visible
	if _presses.released(self, event, listening):
		return
	if event is InputEventJoypadMotion:
		_tilt(event)
		return
	if not listening:
		return
	# A name uses Space, Enter and the horizontal arrows for editing.
	if event is InputEventKey and get_viewport().gui_get_focus_owner() is LineEdit \
			and not Prompt.is_back(event) and not event.is_action_pressed("ui_up", true) \
			and not event.is_action_pressed("ui_down", true):
		return
	var shoulder: int = 0
	if event is InputEventJoypadButton and event.pressed:
		if event.button_index == JOY_BUTTON_LEFT_SHOULDER:
			shoulder = -1
		elif event.button_index == JOY_BUTTON_RIGHT_SHOULDER:
			shoulder = 1
	if shoulder != 0:
		_presses.use(self, event)
		_turn_page(shoulder)
	elif Prompt.is_back(event):
		_presses.use(self, event)
		if not event.is_echo():
			resume.emit()
	elif Prompt.is_accept(event):
		_presses.use(self, event)
		if not event.is_echo():
			_accept()
	else:
		for action: StringName in DIRECTIONS:
			if not event.is_action_pressed(action, true):
				continue
			if DIRECTIONS[action].x != 0 and event is InputEventKey \
					and get_viewport().gui_get_focus_owner() is HSlider:
				# The engine's slider steps for a key and its repeats. For a
				# gamepad it would go on stepping after it lost the focus.
				_presses.note(event)
			else:
				_presses.use(self, event)
				_hold(event, DIRECTIONS[action])
				_move(DIRECTIONS[action])
			return


## Repeats a held gamepad direction.
func _hold(event: InputEvent, way: Vector2i) -> void:
	_held_row = _row_of(get_viewport().gui_get_focus_owner())
	_presses.repeat(event, way)


## True while the B that the panel or its dialog used is still held.
func holds_back_button() -> bool:
	return _presses.holds_button(JOY_BUTTON_B) or confirmation.presses.holds_button(JOY_BUTTON_B)


func _notification(what: int) -> void:
	if what in Prompt.AWAY:
		_presses.clear()
		_tilts.clear()
	elif what == NOTIFICATION_WM_POSITION_CHANGED and is_node_ready():
		_fit()


## A stick or trigger that is tilted while the panel or its dialog takes input is
## theirs until it is centred, even after they have closed. The left stick moves
## once for each tilt, and steps a slider for as long as it is held.
func _tilt(event: InputEventJoypadMotion) -> void:
	var asking: bool = confirmation.visible
	var listening := visible or asking
	var id := "%d/%d" % [event.device, event.axis]
	var before: int = _tilts.get(id, 0)
	if not listening and before == 0:
		return
	var now := before
	if absf(event.axis_value) < CENTRED:
		now = 0
	elif absf(event.axis_value) >= TILTED:
		now = int(signf(event.axis_value))
	_tilts[id] = now
	var horizontal := event.axis == JOY_AXIS_LEFT_X
	get_viewport().set_input_as_handled()
	if now != before:
		_presses.untilt(event)
	if not listening or now == 0 or now == before or event.axis not in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y]:
		return
	var way := Vector2i(now, 0) if horizontal else Vector2i(0, now)
	if asking:
		confirmation.tilt(way)
		return
	if horizontal and get_viewport().gui_get_focus_owner() is HSlider:
		_hold(event, way)
	_move(way)


## The shoulder buttons go round the pages.
func _turn_page(step: int) -> void:
	var pages: PackedStringArray = %ProfileFields.pages()
	show_page(pages[posmod(pages.find(%ProfileFields.page) + step, pages.size())])
	_focus_page()


func _accept() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused == null or not is_ancestor_of(focused):
		return
	if focused is LineEdit:
		# A field that got the focus is already edited, without the keyboard. Starting again shows it.
		(focused as LineEdit).unedit()
		(focused as LineEdit).edit()
	elif focused is BaseButton:
		Prompt.press(focused)
	elif focused is HSlider and _row_of(focused) != null:
		_row_of(focused).commit()


func _row_of(control: Node) -> Fields.Row:
	while control != null and not control is Fields.Row:
		control = control.get_parent()
	return control as Fields.Row


## Up and down go from row to row; past them are the pages and Resume. Left and
## right change a row's value.
func _move(step: Vector2i) -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused == null or not is_ancestor_of(focused):
		_focus_page()
		return
	var target: Control
	var row := _row_of(focused)
	if row != null:
		if step.x != 0:
			row.step(step.x, focused)
			return
		target = _row_beside(row, step.y)
		if target == null:
			target = _current_tab() if step.y < 0 else %Resume
	elif focused.get_parent() == %Nav:
		target = _from_tab(focused, step)
	elif focused == %Resume:
		if step == Vector2i.UP:
			target = _content(true) if _portrait else %Nav.get_child(-1)
			if target == null:
				target = _current_tab()
		elif step == Vector2i.RIGHT and not _portrait:
			target = _content(true)
	elif focused == %Close:
		if step == Vector2i.DOWN:
			target = _current_tab()
	else:
		target = _from_session(focused, step)
	if target != null:
		target.grab_focus()
		if _row_of(target) != null:
			%ProfileScroll.ensure_control_visible(_row_of(target))


## The next row in a direction that can be used.
func _row_beside(row: Fields.Row, step: int) -> Control:
	var rows: Array[Fields.Row] = %ProfileFields.page_rows()
	var index := rows.find(row) + step
	while index >= 0 and index < rows.size():
		if rows[index].focus_target() != null:
			return rows[index].focus_target()
		index += step
	return null


## Where the focus goes on entering the list: from below to its end, else to the
## selected row or the start.
func _content(from_below: bool) -> Control:
	var targets: Array[Control] = []
	if %ProfileFields.page == Fields.SESSION:
		targets = %ProfileFields.session_targets()
		targets.append(%Leave)
	else:
		for row: Fields.Row in %ProfileFields.page_rows():
			if row.focus_target() != null:
				targets.append(row.focus_target())
		var selected: Fields.Row = %ProfileFields.selected
		if not from_below and selected != null and selected.focus_target() in targets:
			return selected.focus_target()
	if targets.is_empty():
		return null
	return targets[-1 if from_below else 0]


func _current_tab() -> Button:
	for button: Button in %Nav.get_children():
		if button.get_meta("page") == %ProfileFields.page:
			return button
	return null


## The pages are a column beside the list, or a row above it.
func _from_tab(tab: Control, step: Vector2i) -> Control:
	var index := tab.get_index()
	var along := step.x if _portrait else step.y
	if along < 0:
		return %Nav.get_child(index - 1) if index > 0 else null
	if along > 0:
		if index + 1 < %Nav.get_child_count():
			return %Nav.get_child(index + 1)
		return null if _portrait else %Resume
	if not _portrait:
		return _content(false) if step == Vector2i.RIGHT else null
	if step == Vector2i.UP:
		return %Close
	var target := _content(false)
	return target if target != null else %Resume


## The session page's buttons are a grid with Leave below it.
func _from_session(focused: Control, step: Vector2i) -> Control:
	var targets: Array[Control] = %ProfileFields.session_targets()
	targets.append(%Leave)
	var here := focused.get_global_rect()
	var best: Control
	var nearest := INF
	for other: Control in targets:
		var there := other.get_global_rect()
		var offset := there.get_center() - here.get_center()
		var same_line := there.position.y < here.end.y - 1 and there.end.y > here.position.y + 1
		var distance := INF
		if step.x != 0:
			if same_line and offset.x * step.x > 0:
				distance = absf(offset.x)
		elif not same_line and offset.y * step.y > 0:
			# The next line first, then the closest button on it.
			distance = absf(offset.y) * size.x + absf(offset.x)
		if other != focused and distance < nearest:
			best = other
			nearest = distance
	if best != null:
		return best
	if step == Vector2i.UP or (step == Vector2i.LEFT and not _portrait):
		return _current_tab()
	return %Resume if step == Vector2i.DOWN else null


func _sync_nav() -> void:
	var pages: PackedStringArray = %ProfileFields.pages()
	var shown := PackedStringArray()
	for button: Button in %Nav.get_children():
		shown.append(button.get_meta("page"))
	if shown != pages:
		var tab := _tab_page(get_viewport().gui_get_focus_owner())
		for button: Button in %Nav.get_children():
			%Nav.remove_child(button)
			button.queue_free()
		for id: String in pages:
			_add_tab(id)
		if not tab.is_empty():
			_focus_tab(tab)
	for button: Button in %Nav.get_children():
		button.set_pressed_no_signal(button.get_meta("page") == %ProfileFields.page)
		button.text = _page_name(button.get_meta("page"))
	# New names can need another width.
	if not _portrait and %Card.size.x > 0 and _rail_width() != _rail:
		_place_columns()
		_fit_help()


## The page of a page button, or nothing for any other control.
func _tab_page(control: Control) -> String:
	return control.get_meta("page") if control != null and control.get_parent() == %Nav else ""


## Focuses a page's button, or the current page's when the categories have merged
## or split and that page is gone.
func _focus_tab(id: String) -> void:
	for button: Button in %Nav.get_children():
		if button.get_meta("page") == id:
			button.grab_focus()
			return
	var current := _current_tab()
	if current != null:
		current.grab_focus()


func _page_name(id: String) -> String:
	match id:
		Fields.SESSION:
			return Texts.t("session.title")
		Fields.SETTINGS:
			return Texts.t("settings.title")
	return Kinds.GROUPS[id].name


func _add_tab(id: String) -> void:
	var button := Button.new()
	button.name = id.to_pascal_case()
	button.set_meta("page", id)
	button.toggle_mode = true
	button.button_group = _nav_group
	button.text = _page_name(id)
	button.accessibility_name = button.text
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	var icon: String = id if id in [Fields.SESSION, Fields.SETTINGS] else Kinds.GROUPS[id].icon
	button.set_meta("icon", load("res://shell/ui/icons/%s.svg" % icon))
	button.pressed.connect(show_page.bind(id))
	%Nav.add_child(button)
	button.custom_minimum_size = Vector2(_size("touch"), _size("touch"))
	_style_tab(button)


func _style_tab(button: Button) -> void:
	button.theme_type_variation = &"CouchTabButton" if _portrait else &"CouchRailButton"
	button.icon = null if _portrait else button.get_meta("icon")
	button.alignment = HORIZONTAL_ALIGNMENT_CENTER if _portrait else HORIZONTAL_ALIGNMENT_LEFT
	button.autowrap_mode = TextServer.AUTOWRAP_OFF if _portrait else TextServer.AUTOWRAP_WORD_SMART
	# A few tabs share the sheet's width; more of them scroll.
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL


## While the sheet is open the game picture moves up to stay visible: from the
## top of the safe area when it is taller than the band above the sheet, else in
## the middle of the band. Its size never changes, which would cancel input.
func _place_picture() -> void:
	if _attempt == null or not is_instance_valid(_attempt.image) or _attempt.image.texture == null:
		return
	var image := _attempt.image
	var offset := 0.0
	var picture := image.texture.get_size()
	if _portrait and picture.x > 0 and picture.y > 0:
		var height := picture.y * minf(image.size.x / picture.x, image.size.y / picture.y)
		var top: float = $SafeArea.position.y
		var band: float = %Card.position.y * $SafeArea.scale.y
		var at := top if height > band else top + (band - height) / 2
		offset = roundf(at - (image.size.y - height) / 2)
	_move_picture(offset)


## The panel can hear of a new screen size before the picture does. Moving it then
## would fix it at its old size, so it takes the new one with the move.
func _move_picture(offset: float) -> void:
	_attempt.image.position.y = offset
	_attempt.image.size = _attempt.image.get_parent_area_size()


## Touch positions assume an unmoved picture, so it goes back before any input
## is forwarded again.
func _restore_picture() -> void:
	if _attempt == null or not is_instance_valid(_attempt.image):
		return
	if _attempt.image.resized.is_connected(_place_picture):
		_attempt.image.resized.disconnect(_place_picture)
	_move_picture(0)


## Return whether the player changed the layer, even when the session
## closes the panel. An unchanged preference keeps a runtime downgrade.
func close() -> bool:
	# Escape can ask about leaving while the panel itself is closed.
	_asker = null
	_asker_row = null
	_presses.stop_repeating()
	confirmation.hide()
	_reset_confirmation()
	if not visible:
		return false
	# Text fields save on focus exit. Hiding the panel refreshes the screen below.
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit and is_ancestor_of(focused):
		focused.release_focus()
	# A number still waiting on a slider is applied; one that needs the dialog is
	# dropped, as no dialog can open now.
	_closing = true
	%ProfileFields.commit()
	_closing = false
	%ProfileFields.drop_edits()
	_restore_picture()
	_memory.close(size)
	hide()
	%ProfileFields.join_draft = null
	var layer_changed := _device != null and _layer_on_open != _device.preferred_layer()
	_device = null
	if _attempt != null:
		_attempt.view._stop_frame_metrics()
		_attempt = null
	set_process(false)
	return layer_changed


## Frees the rows of a session that is over.
func unload() -> void:
	_memory.unload()


func _frame() -> void:
	_frames += 1


func _process(delta: float) -> void:
	if confirmation.visible:
		_presses.stop_repeating()
	var way := _presses.due(delta)
	# Left and right work one row's value, so they end where its focus does.
	if way.x != 0 and _row_of(get_viewport().gui_get_focus_owner()) != _held_row:
		_presses.stop_repeating()
	elif way != Vector2i.ZERO:
		_move(way)
	if _attempt == null:
		return
	_elapsed += delta
	if _elapsed >= 1:
		%Fps.text = Texts.t("metrics.fps_ready", {"value": Texts.number(roundi(_frames / _elapsed))})
		_elapsed = 0
		_frames = 0


func refresh() -> void:
	if _device != null:
		%ProfileFields.refresh_device(_device)
	if _attempt == null:
		if _device != null:
			%ProfileFields.refresh_picture_resolution(_device.picture_resolution)
			%ProfileFields.refresh_motion(_device.moving_effects, _device.moving_particles, _device.moving_background)
			%ProfileFields.refresh_sound(_device.sound, _device.sound_volume, "")
			_sync_nav()
		return
	var allowed := _host_allowed()
	var focused := get_viewport().gui_get_focus_owner()
	%Access.text = Texts.t("session.playing") if _attempt.allowed else Texts.t("session.view_only")
	%Banner.visible = not _attempt.allowed
	%SharedScreen.visible = _attempt.shared_screen
	var no_sound := _attempt.sound.reason()
	%Transport.text = "\n".join(PackedStringArray([_attempt.transport.note, no_sound])).strip_edges()
	%Transport.visible = not %Transport.text.is_empty()
	if _attempt.profile == null:
		%ProfileFields.refresh_rate(_attempt.values.get("refreshRate", 0), allowed)
	else:
		%ProfileFields.refresh(_attempt.profile, allowed)
	if _attempt.host != null:
		var host := _attempt.host
		%ProfileFields.refresh_picture_resolution(host.picture_resolution)
		%ProfileFields.refresh_motion(not host.static_shaders, not host.static_particles,
				not host.static_background, host.shaders_refused)
	%ProfileFields.refresh_sound(_attempt.sound.wanted, _attempt.sound.volume, no_sound)
	_sync_nav()
	if not allowed and not _pending_edit.is_empty():
		confirmation.dismiss()
	else:
		_ask_again()
	# A slider that can no longer be used gives its focus up.
	if focused != null and is_ancestor_of(focused) and get_viewport().gui_get_focus_owner() == null:
		_focus_page()


## An open question shows the values as they are now. When the host changes one
## of them it is asked again, and when nothing is left to ask about, the rest of
## the change is applied.
func _ask_again() -> void:
	if _pending_edit.is_empty() or not confirmation.visible:
		return
	var edit := _pending_edit
	var changes: PackedStringArray = %ProfileFields.describe_changes(_attempt.profile, edit.method, edit.args)
	if changes == confirmation.details:
		return
	if changes.is_empty():
		confirmation.hide()
		_reset_confirmation()
		_edit(edit.method, edit.args, true)
		_restore_focus()
	else:
		confirmation.details = changes
		confirmation.popup_centered()


func ask_leave() -> void:
	_reset_confirmation()
	_asker = %Leave if visible else null
	_asker_row = null
	confirmation.message = Texts.t("shell.leave_this_session")
	confirmation.ok_text = Texts.t("session.leave_short")
	confirmation.ok_variation = &"CouchDangerButton"
	confirmation.popup_centered()


func _set_rate(rate: int) -> void:
	if _attempt == null:
		return
	if not confirmation.visible and _host_allowed() and rate != _attempt.values.get("refreshRate", 0):
		change_rate.emit(rate)
	# The row shows the host's rate until the host reports the new one.
	refresh()


func _reset_confirmation() -> void:
	_pending_edit = {}
	confirmation.details = PackedStringArray()


func _choose(kind: String, id: String, revision: int) -> void:
	if _attempt == null or confirmation.visible:
		return
	if _attempt.select(kind, id, revision):
		if kind == "action":
			resume.emit()
		else:
			refresh()


## Without control of the host only this device's settings can be changed.
func _edit(method: String, args: Dictionary, confirmed := false) -> void:
	if _attempt == null or _attempt.profile == null:
		return
	var profile := _attempt.profile
	var allowed := _host_allowed()
	var reply := {}
	if not confirmation.visible and (allowed or profile.device_only(method, args)):
		reply = profile.change(method, args, confirmed)
	# Also puts a control back when the change did not happen.
	%ProfileFields.refresh(profile, allowed, true)
	_sync_nav()
	if reply.get("needs_host_confirm", false):
		var changes: PackedStringArray = %ProfileFields.describe_changes(profile, method, args)
		# The core asks for every host setting that is named, changed or not.
		if changes.is_empty():
			_edit(method, args, true)
		# A closing panel drops the change instead of asking.
		elif not _closing:
			_pending_edit = {"method": method, "args": args}
			_remember_asker()
			confirmation.message = Texts.t("settings.confirm_all")
			confirmation.details = changes
			confirmation.ok_text = Texts.t("common.change")
			confirmation.ok_variation = &"CouchMainButton"
			confirmation.popup_centered()
	elif reply.get("ok", false):
		var sent := Kinds.to_send(profile.definitions.settings, reply.live)
		if not sent.is_empty():
			_attempt.event({"type": "settings", "values": sent})


## A row's focused control asked, or else the one it would give the focus to.
func _remember_asker() -> void:
	_asker_row = %ProfileFields.asked
	_asker = null
	if _asker_row == null:
		return
	var focused := get_viewport().gui_get_focus_owner()
	_asker = focused if focused != null and _asker_row.is_ancestor_of(focused) else _asker_row.focus_target()


## After the dialog, focus goes back to the control that asked.
func _restore_focus() -> void:
	var control := _asker
	_asker = null
	if not visible or control == null:
		return
	# A stepper's arrow can have reached its end, and access can have been lost.
	if not control.is_visible_in_tree() or control.focus_mode == Control.FOCUS_NONE \
			or (control is BaseButton and (control as BaseButton).disabled):
		control = _asker_row.focus_target() if _asker_row != null and _asker_row.is_visible_in_tree() else null
	if control != null:
		control.grab_focus()
	else:
		_focus_page()


func _cancelled() -> void:
	_reset_confirmation()
	_restore_focus()


## The confirmation asks either about a change or about leaving.
func _confirm() -> void:
	var edit := _pending_edit
	_reset_confirmation()
	if edit.is_empty():
		_restore_focus()
		leave.emit()
	else:
		_edit(edit.method, edit.args, true)
		_restore_focus()


func _enter_tree() -> void:
	Texts.localize_scene(self)
