extends Control

const Texts = preload("res://shell/ui/texts.gd")

signal cancelled
## Gamepad B, for an owner whose Back leaves a connection.
signal back_requested
## The height of what stands over Cancel may have changed.
signal relaid

const ScreenLayout = preload("screen_layout.gd")
const Prompt = preload("confirm_dialog.gd")
const JoinSteps = preload("join_steps.gd")
const STEP_TEXTS: Dictionary[String, String] = {"reach": "join.step_reach", "players": "join.step_players",
	"seat": "join.step_seat", "starting": "join.step_start", "joining": "join.step_lobby",
	"picture": "join.step_picture"}


## Gamepad A and B for a screen before a session. The engine's own focus moves
## follow the directions.
class Gamepad:
	const MOVES: Array[StringName] = [&"ui_left", &"ui_right", &"ui_up", &"ui_down"]

	var presses := Prompt.Presses.new()

	## Call from `_input`; true when the event is used up. A press that finds no
	## focus on the screen only takes `fallback`, which gives the screen one.
	func take(screen: CanvasItem, event: InputEvent, back: Callable, fallback: Callable) -> bool:
		var listening: bool = screen.is_visible_in_tree()
		if presses.released(screen, event, listening):
			return true
		if not listening or not (event is InputEventJoypadButton or event is InputEventJoypadMotion) \
				or not event.is_pressed():
			return false
		var focused: Control = screen.get_viewport().gui_get_focus_owner()
		var inside: bool = focused != null and screen.is_ancestor_of(focused)
		var button: int = (event as InputEventJoypadButton).button_index if event is InputEventJoypadButton else -1
		if button == JOY_BUTTON_B:
			presses.use(screen, event)
			back.call()
		elif button == JOY_BUTTON_A:
			presses.use(screen, event)
			if not inside:
				fallback.call()
			elif focused is BaseButton:
				Prompt.press(focused as BaseButton)
			elif focused is LineEdit:
				(focused as LineEdit).edit()
		elif not inside and MOVES.any(func(move: StringName) -> bool: return event.is_action_pressed(move)):
			presses.use(screen, event)
			fallback.call()
		else:
			return false
		return true

	## True while a B this screen used is still held, which may also arrive as Back.
	func holds_back_button() -> bool:
		return presses.holds_button(JOY_BUTTON_B)


## The mark of one step: a filled dot, a turning ring or an empty ring.
class Mark extends Control:
	var state := ""
	var still := false
	var _turn := 0.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		size_flags_vertical = Control.SIZE_SHRINK_BEGIN

	func show_state(value: String) -> void:
		if state != value:
			state = value
			queue_redraw()
		set_process(state == "running" and not still)

	func _process(delta: float) -> void:
		_turn = fmod(_turn + delta * TAU, TAU)
		queue_redraw()

	func _draw() -> void:
		var width := get_theme_constant("icon_stroke_tenths", "Couch") / 10.0
		var radius := (minf(size.x, size.y) - width) / 2.0
		var accent := get_theme_color("accent", "Couch")
		if state == "done":
			draw_circle(size / 2.0, radius + width / 2.0, accent, true, -1.0, true)
		elif state == "running":
			draw_arc(size / 2.0, radius, _turn, _turn + TAU * 0.75, 32, accent, width, true)
		else:
			draw_arc(size / 2.0, radius, 0.0, TAU, 32, get_theme_color("line", "Couch"), width, true)


var gamepad := Gamepad.new()
## The client's monotonic time in milliseconds, for the list of steps.
var clock := Callable()
## The system asks for less motion, and the running step's ring stands still.
var still := DisplayServer.accessibility_should_reduce_animation() == 1
var _covered: bool = false
var _steps: JoinSteps
var _joining := false
var _rows: Dictionary[String, HBoxContainer] = {}
var _scroll: ScrollContainer
var _body: VBoxContainer
var _list: VBoxContainer
var _slow: Label
var _extra: Label
var _spoken: Label
var _tick: Timer
var _bold: FontVariation
## The row the list last scrolled to.
var _followed := ""

@onready var _area: Control = $SafeArea
@onready var _message: Label = %Message


func _ready() -> void:
	_style()
	_message.minimum_size_changed.connect(_fit_message)
	_fit_message()
	%Cancel.pressed.connect(func() -> void: cancelled.emit())
	resized.connect(_fit)
	visibility_changed.connect(func() -> void:
		if not visible:
			end_steps())
	_fit()


func _notification(what: int) -> void:
	if what in Prompt.AWAY:
		gamepad.presses.clear()
	elif is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


## The title and Cancel alone. A list of steps ends.
func present(host_name: String) -> void:
	end_steps()
	rename(host_name)
	_appear()


## Another address of the host won.
func rename(host_name: String) -> void:
	_message.text = Texts.t("hosts.connecting_to", {"host": ScreenLayout.display_text(host_name)})
	if _steps != null:
		_arrange()


func _appear() -> void:
	show()
	_fit()
	if not _covered:
		%Cancel.grab_focus()


## The steps before the player form, for the host this view was just presented with.
func connecting_steps(players: bool) -> void:
	_joining = false
	_start_steps(JoinSteps.connecting(players, clock))


## The steps after Join. A list after Join that already runs keeps its times.
func joining_steps(player_name: String) -> void:
	if _steps != null and _joining:
		return
	end_steps()
	_joining = true
	_message.text = Texts.t("join.joining_as", {"name": ScreenLayout.display_text(player_name)})
	_appear()
	_start_steps(JoinSteps.joining(clock))


func is_stepping() -> bool:
	return _steps != null


## The host's offer is there.
func offered() -> void:
	if _steps != null:
		_steps.offered()
		_render()


## A `progress` record. Without a list of steps its text takes the title's place.
func progress(text: String, stage := "") -> void:
	if _steps == null:
		report(text)
		return
	_steps.progress(ScreenLayout.display_text(text), stage)
	_render()


## The host's picture is on its way.
func stream() -> void:
	if _steps != null:
		_steps.stream()
		_render()


func end_steps() -> void:
	if _steps == null:
		return
	_steps = null
	_tick.stop()
	for row: HBoxContainer in _rows.values():
		row.free()
	_rows.clear()
	_slow.text = ""
	_slow.hide()
	_extra.text = ""
	_extra.hide()
	_spoken.text = ""
	_scroll.hide()
	_arrange()


func _start_steps(steps: JoinSteps) -> void:
	if _scroll == null:
		_build()
	_steps = steps
	_followed = ""
	_scroll.show()
	_scroll.scroll_vertical = 0
	_arrange()
	_render()


func _build() -> void:
	_scroll = ScrollContainer.new()
	_scroll.name = "Steps"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# The times stand off the scroll bar. Without a bar they end where the list does.
	_scroll.add_theme_constant_override("scrollbar_h_separation", _size("space_2"))
	# A window or a warning that changes must not leave the running row out of view.
	_scroll.resized.connect(_reveal_running, CONNECT_DEFERRED)
	var center := $SafeArea/Margin/Center
	center.add_child(_scroll)
	center.move_child(_scroll, _message.get_parent().get_index() + 1)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# The long-wait line stands off the last row as far as one row does from the next.
	_body.add_theme_constant_override("separation", _size("space_4"))
	_scroll.add_child(_body)
	_list = VBoxContainer.new()
	_list.name = "List"
	_list.add_theme_constant_override("separation", _size("space_4"))
	_body.add_child(_list)
	_slow = _note("Slow")
	_extra = _note("Extra")
	_spoken = Label.new()
	_spoken.name = "Spoken"
	_spoken.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	_spoken.accessibility_live = AccessibilityServer.LIVE_POLITE
	# Read out, and never seen: an invisible control is not read.
	_spoken.modulate.a = 0.0
	_spoken.clip_text = true
	_spoken.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_spoken)
	_tick = Timer.new()
	_tick.one_shot = true
	_tick.timeout.connect(_render)
	add_child(_tick)


func _note(node_name: String) -> Label:
	var note := _line(node_name)
	note.theme_type_variation = &"CouchMutedLabel"
	note.hide()
	_body.add_child(note)
	return note


func _line(node_name: String) -> Label:
	var line := Label.new()
	line.name = node_name
	line.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return line


## With steps the title stands at the top and Cancel at the bottom, in one column, so
## that a list that grows or shrinks does not move them. Without, both are centred.
## The column is as much wider as the text is larger.
func _arrange() -> void:
	var stepping := _steps != null
	var text_scale := maxf(1.0, float(get_theme_font_size("font_size", "Label")) / _size("text_m"))
	var column := minf(_size("dialog") * text_scale, _area.size.x - _size("space_6") * 2)
	var width := column if stepping else 0.0
	var center := $SafeArea/Margin/Center as Control
	var title := _message.get_parent() as Control
	title.size_flags_horizontal = Control.SIZE_SHRINK_CENTER if stepping else Control.SIZE_FILL
	# Under a list the title has two lines in an upright window and one in a low one, which
	# leaves the list its room. The one line is as wide as the column, and past it as far
	# as the window goes. Never wrap and trim at once: such a label gets no size.
	var wraps := stepping and _area.size.y >= _area.size.x
	title.custom_minimum_size.x = width
	if stepping and not wraps:
		var text_width := _message.get_theme_font("font").get_string_size(_message.text,
				HORIZONTAL_ALIGNMENT_LEFT, -1, _message.get_theme_font_size("font_size")).x
		title.custom_minimum_size.x = clampf(ceilf(text_width), column, _area.size.x - _size("space_6") * 2)
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if stepping else HORIZONTAL_ALIGNMENT_CENTER
	_message.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING if wraps \
			else TextServer.OVERRUN_TRIM_ELLIPSIS
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if wraps else TextServer.AUTOWRAP_OFF
	_message.max_lines_visible = 2 if wraps else -1
	_space(_size("space_4"), _size("space_4") if stepping else 0)
	var cancel := %Cancel as Button
	var actions := cancel.get_parent() as Control
	if actions != center:
		actions.size_flags_horizontal = Control.SIZE_SHRINK_CENTER if stepping else Control.SIZE_FILL
		actions.custom_minimum_size.x = width
		cancel.size_flags_horizontal = Control.SIZE_EXPAND_FILL if stepping else Control.SIZE_SHRINK_CENTER
	if _scroll != null:
		_scroll.custom_minimum_size.x = column
	_fit_message()


## The space between the parts of the column, and over and under it.
func _space(gap: int, margin: int) -> void:
	$SafeArea/Margin/Center.add_theme_constant_override("separation", gap)
	for side: String in ["margin_top", "margin_bottom"]:
		$SafeArea/Margin.add_theme_constant_override(side, margin)


## Warnings under the list take the height of their text, up to the room that the rest
## leaves, and scroll beyond it. The list takes what is left, and at least its running
## row stays whole. A window that is short of room for both is laid out tighter.
func fit_notes(notes: ScrollContainer, warning: Label) -> void:
	notes.visible = warning.visible
	var wanted := warning.get_combined_minimum_size().y if warning.visible else 0.0
	var gap := _size("space_4")
	var margin := 0
	if _steps != null:
		var running: HBoxContainer = _rows.get(_followed)
		_scroll.custom_minimum_size.y = running.get_combined_minimum_size().y if running != null else 0.0
		margin = gap
		if notes.visible and _room(notes, gap, margin) < wanted:
			gap = _size("space_2")
			margin = _size("space_1")
	_space(gap, margin)
	notes.custom_minimum_size.y = clampf(wanted, 0, maxf(_room(notes, gap, margin), 0))


## The height that is left for `notes` in the column.
func _room(notes: Control, gap: int, margin: int) -> float:
	var room := _area.size.y - margin * 2
	for child: Control in $SafeArea/Margin/Center.get_children():
		if child != notes and child.visible:
			room -= child.get_combined_minimum_size().y + gap
	return room


func _render() -> void:
	if _steps == null:
		return
	_list.visible = _steps.is_shown()
	if _list.visible:
		var shown: Array[String] = []
		var running := ""
		for step: Dictionary in _steps.list():
			var row := _row(step)
			_list.move_child(row, shown.size())
			shown.append(step.id)
			if step.state == "running":
				running = step.id
		for id: String in _rows.keys():
			if id not in shown:
				_rows[id].free()
				_rows.erase(id)
		# The list scrolls only when something new comes, and then not under a finger.
		if _followed != running:
			_followed = running
			relaid.emit.call_deferred()
			_reveal_running.call_deferred()
		if _steps.is_slow() and _slow.text.is_empty():
			_slow.text = Texts.t("join.slow_app")
			_slow.show()
			_reveal.call_deferred(_slow)
	_tick.start(maxi(_steps.next_ms(), 1) / 1000.0)


func _reveal_running() -> void:
	_reveal(_rows.get(_followed))


func _reveal(control: Variant) -> void:
	if is_instance_valid(control) and _scroll.is_ancestor_of(control):
		_scroll.ensure_control_visible(control)


func _row(step: Dictionary) -> HBoxContainer:
	var row: HBoxContainer = _rows.get(step.id)
	if row == null:
		row = HBoxContainer.new()
		row.name = step.id
		row.add_theme_constant_override("separation", _size("space_2"))
		var mark := Mark.new()
		mark.name = "Mark"
		mark.still = still
		mark.custom_minimum_size = Vector2.ONE * _size("icon_small")
		row.add_child(mark)
		var title := _line("Name")
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(title)
		var time := _line("Time")
		time.autowrap_mode = TextServer.AUTOWRAP_OFF
		time.theme_type_variation = &"CouchMutedLabel"
		time.add_theme_font_size_override("font_size", _size("text_m"))
		time.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		row.add_child(time)
		row.minimum_size_changed.connect(relaid.emit, CONNECT_DEFERRED)
		_list.add_child(row)
		_rows[step.id] = row
	var state: String = step.state
	(row.get_node("Mark") as Mark).show_state(state)
	var label := row.get_node("Name") as Label
	var text: String = step.label if not (step.label as String).is_empty() else Texts.t(STEP_TEXTS[step.id])
	label.text = text
	label.add_theme_color_override("font_color", get_theme_color(
			{"done": "muted", "running": "text", "waiting": "edge"}[state], "Couch"))
	if state == "running":
		label.add_theme_font_override("font", _strong())
		if _spoken.text != text:
			_spoken.text = text
	else:
		label.remove_theme_font_override("font")
	var seconds: int = step.seconds
	(row.get_node("Time") as Label).text = "" if seconds < 0 \
			else Texts.t("join.seconds", {"seconds": Texts.number(seconds)})
	return row


func _strong() -> FontVariation:
	if _bold == null:
		_bold = FontVariation.new()
		_bold.base_font = get_theme_font("font", "Label")
		_bold.variation_embolden = 0.6
	return _bold


## While another screen is over this one, nothing here takes focus or input.
func cover(covered: bool) -> void:
	_covered = covered
	focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED if covered else Control.FOCUS_BEHAVIOR_INHERITED
	if not covered and is_visible_in_tree():
		%Cancel.grab_focus()


func _input(event: InputEvent) -> void:
	if _covered:
		gamepad.presses.released(self, event, false)
	else:
		gamepad.take(self, event, back_requested.emit, %Cancel.grab_focus)


func _fit() -> void:
	ScreenLayout.fit_phone(self, _area)
	if _steps != null:
		_arrange()


## The theme gives colours and text sizes; the lengths it has no style for are set here.
func _style() -> void:
	$Background.color = get_theme_color("ground", "Couch")
	for margin: String in ["margin_left", "margin_right"]:
		$SafeArea/Margin.add_theme_constant_override(margin, _size("space_6"))
	$SafeArea/Margin/Center.add_theme_constant_override("separation", _size("space_4"))
	%Cancel.custom_minimum_size = Vector2(_size("touch") * 2, _size("touch"))


## The line clips what is longer than it, so it follows the height of its text.
func _fit_message() -> void:
	_message.get_parent().custom_minimum_size.y = _message.get_combined_minimum_size().y
	relaid.emit.call_deferred()


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


## A text of the client's own. Under a list of steps it has a line of its own.
func report(text: String) -> void:
	if _steps != null:
		_extra.text = ScreenLayout.display_text(text)
		_extra.show()
		_reveal.call_deferred(_extra)
		return
	_message.text = ScreenLayout.display_text(text)


func _enter_tree() -> void:
	Texts.localize_scene(self)
