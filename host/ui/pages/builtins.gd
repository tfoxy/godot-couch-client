extends RefCounted
## The built-in pages use the same registration, layout and navigation as game pages.

const Players := preload("players.gd")
const Textures := preload("textures.gd")
const Mods := preload("mods.gd")
const CouchPlay := preload("couch_play.gd")
const Help := preload("help.gd")

var dialog: Control
var _notice_cards: Dictionary = {}
var _notice_maker: Variant


func _init(host: Control) -> void:
	dialog = host


func register() -> void:
	dialog.places.add_page("couch_play", 100, {}, _make_couch_play)
	dialog.places.add_page("players", 200, {}, _make_players)
	dialog.places.add_page("textures", 300, {}, _make_textures)
	dialog.places.add_page("mods", 400, {}, _make_mods)


func prepare() -> void:
	dialog._notice_stack = VBoxContainer.new()
	dialog._notice_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dialog._page_stack = VBoxContainer.new()
	# A fixed content width keeps the scrollbar in the page margin.
	dialog._page_stack.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	dialog._notice_scroll.add_child(dialog._page_stack)
	dialog._page_stack.add_child(dialog._notice_stack)
	dialog._help_page = Help.new(dialog)
	dialog._help_page.name = "HelpContent"
	dialog._page_stack.add_child(dialog._help_page)
	dialog._help_page.hide()


func refresh(section: String) -> void:
	if section in ["", "notices"]:
		_refresh_notices()
	if is_instance_valid(dialog._players) and section in ["", "players", "textures", "player_view"]:
		dialog._players.refresh(section)
	for pair in [[dialog._textures, "textures"], [dialog._mods, "mods"], [dialog._couch_play, "couch_play"], [dialog._help_page, "help"]]:
		if is_instance_valid(pair[0]) and section in ["", pair[1]]:
			pair[0].refresh(section)


func after_build(id: String) -> void:
	if id == "players" and is_instance_valid(dialog._players):
		dialog._page_stack.add_child(dialog._players.report_view)
		dialog._players.refresh()


func refresh_built_pages() -> void:
	for content in [dialog._textures, dialog._mods, dialog._couch_play]:
		if is_instance_valid(content):
			content.refresh()


func focus_after_refresh() -> void:
	if is_instance_valid(dialog._mods):
		dialog._mods.focus_after_refresh()


func layout() -> void:
	_layout_pages()
	if is_instance_valid(dialog._players):
		dialog._players.layout()
	for content in [dialog._textures, dialog._mods, dialog._couch_play, dialog._help_page]:
		if is_instance_valid(content) and content.visible and content.get_parent().visible:
			content.layout()


func rail_info() -> Dictionary:
	var builtins: Dictionary = {}
	var couch: Dictionary = dialog.sections.values.get("couch_play", {})
	if couch.get("available", false):
		var mode_title: String = ""
		for mode in couch.get("modes", []):
			if mode.get("id", "") == couch.get("mode", ""):
				mode_title = mode.get("title", "")
		builtins["couch_play"] = _page_info("couch_play", "play", mode_title)
	var people: Dictionary = dialog.sections.values.get("players", {})
	var count: int = people.get("people", []).size()
	var problems: int = people.get("problems", []).size()
	var value: String = str(count) if count > 0 else dialog.text("players.empty")
	if problems > 0:
		value = dialog.text("players.problems", {"count": count, "problems": problems}, problems)
	builtins["players"] = _page_info("players", "players", value, problems > 0)
	var textures: Dictionary = dialog.sections.values.get("textures", {})
	if textures.get("available", false):
		var state: String = textures.get("state", "none")
		var total: int = int(textures.get("total", 0))
		var status: String = {"running": "textures.running", "cancelling": "textures.cancelling",
			"ready": "textures.ready", "partial": "textures.partial", "failed": "textures.failed"}.get(state, "textures.none")
		if state == "running" and total == 0:
			status = "textures.preparing"
		var progress: String = dialog.text(status, {"done": int(textures.get("done", 0)), "total": total})
		builtins["textures"] = _page_info("textures", "tex", progress, state in ["none", "partial", "failed"])
	var mods: Dictionary = dialog.sections.values.get("mods", {})
	if mods.get("available", false) and not couch.get("available", false):
		var loaded: int = int(mods.get("loaded", 0))
		var total: int = int(mods.get("total", 0))
		value = str(total) if loaded == total else "%d/%d" % [loaded, total]
		builtins["mods"] = _page_info("mods", "mods", value)
	return builtins


func heading_title(report: bool) -> String:
	if report:
		return dialog.text("players.report")
	if dialog._help_open:
		return dialog.text("help")
	var id: String = dialog.selected_page
	if id == "players":
		var people: Dictionary = dialog.sections.values.get("players", {})
		if people.get("people", []).is_empty() and people.get("problems", []).is_empty():
			return dialog.text("players.solo" if dialog.options.solo else "players.join")
	for info in dialog.pages:
		if info.id == id:
			return dialog.text("textures.title") if id == "textures" else info.title
	return ""


func _page_info(id: String, icon: String, value: String, warn: bool = false) -> Dictionary:
	return {"id": id, "title": dialog.text(id), "icon": icon, "value": value, "warn": warn}


func _make_players() -> Control:
	dialog._players = Players.new(dialog)
	return dialog._players


func _make_textures() -> Control:
	dialog._textures = Textures.new(dialog)
	return dialog._textures


func _make_mods() -> Control:
	dialog._mods = Mods.new(dialog)
	return dialog._mods


func _make_couch_play() -> Control:
	dialog._couch_play = CouchPlay.new(dialog)
	return dialog._couch_play


func _refresh_notices() -> void:
	var notices: Array = dialog.sections.values.get("notices", [])
	var maker: Variant = dialog.options.get("make_button")
	var remaining := _notice_cards.duplicate()
	_notice_cards.clear()
	for value in notices:
		var notice: Dictionary = value
		var id: String = notice.get("id", "")
		if _notice_cards.has(id):
			continue
		var card: PanelContainer = remaining.get(id)
		if is_instance_valid(card) and (card.get_meta("notice") != notice or _notice_maker != maker):
			dialog._notice_stack.remove_child(card)
			card.queue_free()
			card = null
		if card == null:
			card = _make_notice(notice)
		dialog._notice_stack.move_child(card, _notice_cards.size())
		_notice_cards[id] = card
		remaining.erase(id)
	for card in remaining.values():
		dialog._notice_stack.remove_child(card)
		card.queue_free()
	_notice_maker = maker


func _make_notice(notice: Dictionary) -> PanelContainer:
	var card := PanelContainer.new()
	card.set_meta("notice", notice)
	card.set_meta("tone", notice.get("tone", "info"))
	dialog._notice_stack.add_child(card)
	var rows := VBoxContainer.new()
	card.add_child(rows)
	var title: Label = dialog._wrap_label(rows, "Title")
	title.text = notice.get("title", "")
	title.visible = not title.text.is_empty()
	var description: Label = dialog._wrap_label(rows, "Text")
	description.text = notice.get("text", "")
	var actions := HFlowContainer.new()
	actions.name = "Actions"
	rows.add_child(actions)
	for action in notice.get("actions", []):
		var role := "main" if action.get("main", false) else "quiet"
		dialog._action_button(actions, "Action", role, action.get("text", ""),
			_notice_action.bind(notice.get("id", ""), action.get("id", "")))
	actions.visible = actions.get_child_count() > 0
	return card


func _layout_pages() -> void:
	dialog._style_scroll(dialog._notice_scroll)
	var gap := ceili(12 * dialog.unit)
	var bar: VScrollBar = dialog._notice_scroll.get_v_scroll_bar()
	dialog._notice_scroll.size = dialog.page_body.size + Vector2(gap + ceili(bar.get_combined_minimum_size().x), 0)
	dialog._page_stack.custom_minimum_size.x = dialog.page_body.size.x
	dialog._notice_stack.add_theme_constant_override("separation", roundi(14 * dialog.unit))
	dialog._page_stack.add_theme_constant_override("separation", roundi(14 * dialog.unit))
	for body in dialog._place_pages.values():
		body.add_theme_constant_override("separation", roundi(14 * dialog.unit))
	for child in dialog._notice_stack.get_children():
		var card := child as PanelContainer
		var tone: String = card.get_meta("tone")
		var style: StyleBoxFlat = dialog._flat("raised" if tone == "info" else "warn-back", 12)
		style.content_margin_left = 20 * dialog.unit
		style.content_margin_right = 20 * dialog.unit
		style.content_margin_top = 16 * dialog.unit
		style.content_margin_bottom = 16 * dialog.unit
		card.add_theme_stylebox_override("panel", style)
		var rows := card.get_child(0) as VBoxContainer
		rows.add_theme_constant_override("separation", roundi(14 * dialog.unit))
		dialog._font(rows.get_node("Title"), 28, "danger" if tone == "error" else "warn" if tone == "warn" else "text", true)
		dialog._font(rows.get_node("Text"), 24, "text")
		var actions := rows.get_node("Actions") as HFlowContainer
		actions.add_theme_constant_override("h_separation", roundi(16 * dialog.unit))
		actions.add_theme_constant_override("v_separation", roundi(10 * dialog.unit))
		for action in actions.get_children():
			var button := action as Control
			dialog._style_action(button, button.get_meta("button_role"), 28)
			var width := minf(dialog.page_body.size.x / dialog.unit - 56, dialog._caption_width(button.get_meta("button_caption"), 28) + 44)
			button.custom_minimum_size = Vector2(width, 54) * dialog.unit


func _notice_action(id: String, action: String) -> void:
	dialog.command.emit("notice_action", {"id": id, "action": action})
