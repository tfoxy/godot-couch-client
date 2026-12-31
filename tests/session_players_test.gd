extends SceneTree
## A scripted HTTP host and a separate listener for the real control messages.

const Entry = preload("res://shell/session/entry.gd")
const Scene = preload("res://shell/session/entry.tscn")
const LIST := "/client/session/players.json"
const OFFER_QUERY := "/client/session/offer.json?minor=1&lang="
const OFFER := OFFER_QUERY + "en"
const ICON := "/client/session/icons/"
const ALEX := {"id": "a", "name": "Alex", "devices": 2, "joinable": true, "host": true}
const SAM := {"id": "b", "name": "Sam", "devices": 1, "joinable": true}

class Host extends "res://shell/session/host.gd":
	var port: int
	var opened: Array[String] = []

	func _open_url(url: String) -> void:
		opened.append(url)

	func control_url() -> String:
		return "ws://127.0.0.1:%d/client/session/control" % port


var entry: Entry
var http := TCPServer.new()
var control := TCPServer.new()
var clients: Dictionary[StreamPeerTCP, String] = {}
var socket: WebSocketPeer
var offer: Dictionary
var snapshot: Dictionary
var invalid := PackedByteArray()
var hold_list := false
var held: StreamPeerTCP
var icons := {}
var paths: Array[String] = []
var inputs: Array[Dictionary] = []
var joins: Array[Dictionary] = []
var aspects: Array[Dictionary] = []
var passed := 0
var failed := 0


func _initialize() -> void:
	if http.listen(0, "127.0.0.1") != OK or control.listen(0, "127.0.0.1") != OK:
		printerr("FAIL fixture listeners")
		quit(1)
		return
	run.call_deferred()


func _process(_delta: float) -> bool:
	if http.is_connection_available():
		clients[http.take_connection()] = ""
	for peer: StreamPeerTCP in clients.keys():
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			clients.erase(peer)
			continue
		clients[peer] += peer.get_string(peer.get_available_bytes())
		if clients[peer].contains("\r\n\r\n"):
			reply(peer, clients[peer].get_slice(" ", 1))
			clients.erase(peer)
	if control.is_connection_available():
		socket = WebSocketPeer.new()
		socket.accept_stream(control.take_connection())
	if socket != null:
		socket.poll()
		while socket.get_available_packet_count():
			var message: Dictionary = JSON.parse_string(socket.get_packet().get_string_from_utf8())
			if message.type == "join":
				joins.append(message)
			elif message.type == "aspect":
				aspects.append(message)
			elif message.type == "input":
				inputs.append(message)
	return false


func reply(peer: StreamPeerTCP, path: String) -> void:
	paths.append(path)
	var body := PackedByteArray()
	var mime := "application/json"
	match path:
		OFFER, OFFER_QUERY + "de": body = JSON.stringify(offer).to_utf8_buffer()
		LIST, LIST + "?lang=en":
			if hold_list:
				held = peer
				return
			body = JSON.stringify(snapshot).to_utf8_buffer() if invalid.is_empty() else invalid
		_:
			if icons.has(path):
				body = icons[path].body
				mime = icons[path].mime
				if body.size() > 256 * 1024:
					peer.put_data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: 262145\r\n\r\n".to_ascii_buffer())
					return
	var header := "HTTP/1.1 200 OK\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n"
	peer.put_data((header % [mime, body.size()]).to_ascii_buffer())
	peer.put_data(body)


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func until_true(condition: Callable, label: String) -> void:
	var deadline := Time.get_ticks_msec() + 4000
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await process_frame
	check(condition.call(), label)
	await process_frame
	await process_frame


func make_host(origin: String) -> Host:
	return Host.new(origin)


func setup(name := "", automatic := false) -> void:
	if entry != null:
		entry.free()
	paths.clear()
	joins.clear()
	aspects.clear()
	invalid.clear()
	socket = null
	offer = {"sessionVersion": 1, "minor": 1, "gameId": "fixture", "streamVersions": [24],
		"players": true, "autoSeat": true, "hostLobby": false,
		"layers": [{"layer": "C", "requires": ["stream"], "fallback": "Live view required",
			"features": [{"id": "view", "label": "Live view"}]}]}
	snapshot = {"revision": 1, "nameEntry": true, "players": [ALEX, SAM]}
	entry = Scene.instantiate()
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry._hosts.settings.session_name = name
	entry._hosts.settings.auto_join = automatic
	entry._hosts.dismiss()
	entry._connecting.present("Fixture")
	var host := make_host("http://127.0.0.1:%d" % http.get_local_port())
	host.port = control.get_local_port()
	entry.add_child(host)
	entry._host = host
	entry._warn("")


func start_list() -> void:
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return entry._selection.rows.buttons.size() == snapshot.players.size() \
		and not entry._selection._loading and paths.has(LIST), "negotiated player list requested")


func expect_join(name: String, id := "") -> void:
	await until_true(func() -> bool: return joins.size() == 1, "one join for %s" % name)
	if joins.is_empty():
		return
	var join := joins[0]
	check(join.name == name and join.layer == "C" and join.minor == 1, "wire name and layer %s" % join)
	check(join.get("playerId", "") == id and join.has("playerId") == not id.is_empty()
		and not join.has("seatId"), "wire player %s" % join)


func press(event: InputEvent) -> void:
	for down: bool in [true, false]:
		event.set("pressed", down)
		root.push_input(event)


func key(code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	press(event)


func pad(code: JoyButton) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = code
	press(event)


func check_names() -> void:
	setup("Remembered", true)
	await entry._fetch(entry._host)
	await expect_join("Remembered")
	check(paths == [OFFER] and not entry._selection.visible, "automatic join skips the list")
	check(entry.get_node("%ConnectingWarning").visible, "automatic HTTP warning")
	setup("Last")
	offer.erase("players")
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return entry._selection.visible, "legacy selection")
	check(entry._selection.visible and entry._selection.player.text == "Last"
		and paths == [OFFER], "host without players keeps the name form")
	key(KEY_ENTER)
	await expect_join("Last")
	for name: String in ["", "Stored"]:
		setup(name)
		snapshot.players = []
		snapshot.nameEntry = false
		await start_list()
		if name.is_empty():
			var edit := entry._selection.player
			check(edit.has_focus() and edit.text.is_empty() and joins.is_empty(), "empty list requires a name")
			edit.text = "New"
			edit.text_submitted.emit(edit.text)
			await expect_join("New")
		else:
			await expect_join(name)
	setup("Last")
	await start_list()
	var screen := entry._selection
	check(screen.player.visible and screen.player.text == "Last" and screen.automatic.visible
		and screen.rows.is_greater_than(screen.automatic), "name entry above players")
	var alex := screen.rows.buttons["a"]
	check(alex.details.text == "Host · 2 devices" and not alex.portrait.visible, "host mark, shared screen, no icon")
	check(not screen.rows.buttons["b"].details.visible, "one device has no mark")
	screen.automatic.button_pressed = true
	screen.player.text = "Typed"
	screen.player.text_submitted.emit("Typed")
	await expect_join("Typed")
	check(Entry.PlayerSettings.new().auto_join, "name join saves automatic choice")


func check_rows() -> void:
	setup()
	snapshot.nameEntry = false
	var full := "🐈".repeat(64)
	snapshot.players[0] = ALEX.merged({"name": full}, true)
	snapshot.players.append({"id": "c", "name": "Unavailable", "devices": 0, "joinable": false,
		"reason": "Waiting for access"})
	await start_list()
	var screen := entry._selection
	var alex := screen.rows.buttons["a"]
	var sam := screen.rows.buttons["b"]
	var disabled := screen.rows.buttons["c"]
	check(not screen.player.visible and not screen.get_node("%Join").visible
		and screen.automatic.is_greater_than(screen.rows), "list alone with checkbox below")
	check(disabled.disabled and disabled.reason.is_visible_in_tree() and disabled.reason.text == "Waiting for access"
		and disabled.reason.get_visible_line_count() > 0, "disabled row shows reason")
	check(alex.has_focus(), "first available row focused")
	key(KEY_TAB)
	check(sam.has_focus(), "keyboard reaches next player")
	key(KEY_TAB)
	check(screen.get_node("%Cancel").has_focus(), "keyboard passes disabled player to Cancel")
	key(KEY_TAB)
	check(screen.automatic.has_focus(), "keyboard reaches automatic join below Cancel")
	sam.grab_focus()
	pad(JOY_BUTTON_DPAD_UP)
	check(alex.has_focus(), "gamepad moves to shared player")
	screen.automatic.button_pressed = true
	pad(JOY_BUTTON_A)
	await expect_join(full, "a")
	var saved := Entry.PlayerSettings.new()
	check(saved.session_name == full and saved.auto_join, "row persists the entire name and checkbox")
	if not joins.is_empty():
		socket.send_text(JSON.stringify({"type": "seat", "viewGeneration": joins[0].viewGeneration,
			"seatId": "01", "playerId": "assigned"}))
		await until_true(func() -> bool: return entry._attempt.player_id == "assigned", "assigned player kept in memory")
	setup()
	await start_list()
	entry._selection.rows.buttons["b"].grab_focus()
	await process_frame
	await process_frame
	key(KEY_ENTER)
	await expect_join("Sam", "b")


func check_exact_name() -> void:
	const LISTED := " Alex "
	setup()
	snapshot.players[0] = ALEX.merged({"name": LISTED}, true)
	await start_list()
	entry._selection.rows.buttons["a"].pressed.emit()
	await expect_join(LISTED, "a")
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(Entry.PlayerSettings.PATH))
	check(data.session_name == LISTED, "listed name stored verbatim")
	var saved := Entry.PlayerSettings.new()
	check(saved.session_name == LISTED, "listed name survives restart")
	socket.send_text(JSON.stringify({"type": "denied", "viewGeneration": joins[0].viewGeneration,
		"code": "place-taken", "text": "Retry"}))
	await until_true(func() -> bool: return joins.size() == 2, "retry listed name")
	check(joins[1].name == LISTED and not joins[1].has("playerId"), "retry uses the exact listed name")
	entry.return_to_hosts("")
	var hosts := entry._hosts
	hosts.settings = saved
	hosts.refresh_settings()
	hosts._player_name.grab_focus()
	hosts._auto_join.grab_focus()
	check(saved.session_name == LISTED, "leaving the Hosts field preserves the listed name")
	entry._toggle_panel()
	var fields := entry._panel.get_node("%ProfileFields")
	fields.get_node("SessionName").control.grab_focus()
	fields.get_node("AutoJoin").control.grab_focus()
	entry._toggle_panel()
	check(Entry.PlayerSettings.new().session_name == LISTED, "leaving Settings preserves the listed name")
	setup(saved.session_name, true)
	await entry._fetch(entry._host)
	await expect_join(LISTED)
	setup()
	await start_list()
	entry._selection.player.text = LISTED
	entry._selection.player.text_submitted.emit(LISTED)
	await expect_join("Alex")


func check_drafts() -> void:
	for action: String in ["resume", "settings", "rename", "switch"]:
		setup("Stored")
		await start_list()
		var screen := entry._selection
		screen.player.text = "My draft"
		screen.automatic.button_pressed = true
		if action == "resume":
			entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
			entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
		else:
			invalid = "invalid".to_ascii_buffer()
			await screen._refresh()
			var retry := screen.get_node("%Retry") as Button
			check(retry.visible and not screen.player.visible, "failed refresh hides the form")
			entry._toggle_panel()
			var fields := entry._panel.get_node("%ProfileFields")
			var name_field := fields.get_node("SessionName").control as LineEdit
			var automatic := fields.get_node("AutoJoin").control as Button
			check(name_field.text == "My draft" and automatic.button_pressed, "Settings shows both drafts")
			if action == "rename":
				name_field.grab_focus()
				name_field.text = "Renamed"
				automatic.grab_focus()
			elif action == "switch":
				automatic.button_pressed = false
			entry._toggle_panel()
			invalid.clear()
			retry.pressed.emit()
		await until_true(func() -> bool: return screen.player.is_visible_in_tree() and not screen._loading,
			"selection returns after " + action)
		var expected := "Renamed" if action == "rename" else "My draft"
		check(screen.player.text == expected and screen.automatic.button_pressed == (action != "switch"),
			"keep drafts except edits made in Settings after " + action)
		var origin := entry._host.origin
		screen.get_node("%Cancel").pressed.emit()
		entry._hosts._select(origin, "Fixture")
		await until_true(func() -> bool: return screen.player.is_visible_in_tree() or entry._attempt != null,
			"pick again after " + action)
		var stored := "Renamed" if action == "rename" else "Stored"
		check(screen.player.is_visible_in_tree() and screen.player.text == stored and not screen.automatic.button_pressed,
			"Cancel clears the unsent draft after " + action)


func check_refresh() -> void:
	setup("Stored")
	for index: int in range(2, 64):
		snapshot.players.append(SAM.merged({"id": str(index)}, true))
	await start_list()
	var screen := entry._selection
	var scroll := screen.get_node("SafeArea/Scroll") as ScrollContainer
	var button := screen.rows.buttons["42"]
	screen.player.text = "Draft"
	screen.player.caret_column = 2
	screen.automatic.button_pressed = true
	button.grab_focus()
	await process_frame
	await process_frame
	var position := scroll.scroll_vertical
	check(position > 0, "focus scrolled down the list")
	snapshot.revision += 1
	snapshot.players[42].name = "Changed"
	snapshot.players[42].devices = 3
	await until_true(func() -> bool: return button.label.text == "Changed", "renamed row updated")
	check(paths.count(LIST) == 2 and button.has_focus() and button.get_index() == 42
		and button.details.text == "3 devices", "same button focused across rename")
	check(screen.player.text == "Draft" and screen.player.caret_column == 2 and screen.automatic.button_pressed
		and scroll.scroll_vertical == position, "draft and scroll position survive refresh")
	hold_list = true
	await until_true(func() -> bool: return held != null, "list update in flight")
	button.pressed.emit()
	snapshot.players.remove_at(42)
	hold_list = false
	reply(held, LIST)
	held = null
	await until_true(func() -> bool: return not screen.rows.buttons.has("42"), "removed player disappears")
	await expect_join("Changed")
	check(not screen.visible and not screen.get_node("%Message").visible
		and Entry.PlayerSettings.new().session_name == "Changed", "departed player joined by the picked name")
	setup()
	await start_list()
	screen = entry._selection
	screen.rows.buttons["a"].grab_focus()
	snapshot.players.pop_front()
	await screen._refresh()
	await process_frame
	check(root.gui_get_focus_owner() != null and joins.is_empty() and not screen.get_node("%Message").visible,
		"losing focus on a removed row neither joins nor shows a refusal")
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(entry._hosts.visible and not screen.visible, "Android Back returns to hosts")


func check_focus_after_move() -> void:
	for size: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = size
		setup("Stored")
		for index: int in range(2, 64):
			snapshot.players.append(SAM.merged({"id": str(index)}, true))
		await start_list()
		var screen := entry._selection
		var scroll := screen.get_node("SafeArea/Scroll") as ScrollContainer
		var button := screen.rows.buttons["42"]
		button.grab_focus()
		await process_frame
		await process_frame
		var area := scroll.get_global_rect().grow(scroll.get_global_transform().get_scale().y + 1)
		check(area.encloses(button.get_global_rect()), "row in view before refresh at %s" % size)
		snapshot.revision += 1
		snapshot.players.reverse()
		await screen._refresh()
		await process_frame
		await process_frame
		check(button.has_focus() and button.get_index() == 21 and area.encloses(button.get_global_rect()),
			"focused player remains visible after reordering at %s" % size)
		for keyboard: bool in [false, true]:
			scroll.scroll_vertical = 0
			snapshot.revision += 1
			await screen._refresh()
			await process_frame
			await process_frame
			check(scroll.scroll_vertical == 0 and button.has_focus(), "manual scroll survives refresh")
			if keyboard:
				key(KEY_ENTER)
			else:
				pad(JOY_BUTTON_A)
			await process_frame
			await process_frame
			check(screen.visible and joins.is_empty() and entry._attempt == null
				and area.encloses(button.get_global_rect()), "first Accept only reveals the row at %s" % size)
			if not screen.visible:
				break
		if screen.visible:
			key(KEY_ENTER)
			await expect_join("Sam", "42")
	root.size = Vector2i(1280, 720)


func check_languages() -> void:
	for offered: Array in [["en", "fr"], ["fr"]]:
		setup()
		offer.languages = offered
		await entry._fetch(entry._host)
		await until_true(func() -> bool: return entry._selection.rows.buttons.size() == 2, "player list")
		var matched := "en" in offered
		check(paths == [OFFER, LIST + ("?lang=en" if matched else "")], "list query %s" % [paths])
		entry._selection.rows.buttons["a"].pressed.emit()
		await expect_join("Alex", "a")
		check(not joins.is_empty() and joins[0].has("lang") == matched
			and joins[0].get("lang", "") == ("en" if matched else ""), "negotiated join language")


func check_errors() -> void:
	setup()
	var original := Entry.Texts._catalogues
	Entry.Texts._catalogues = {"de": {"join.invalid_player_list": "Ungültige Spielerliste."}}
	Entry.Texts.language = "de"
	invalid = '{"revision":1,"nameEntry":false,"players":[],"players":[]}'.to_utf8_buffer()
	await entry._fetch(entry._host)
	var screen := entry._selection
	var retry := screen.get_node("%Retry") as Button
	await until_true(func() -> bool: return retry.visible, "bad list offers retry")
	check(screen.get_node("%Message").text == "Ungültige Spielerliste." and retry.has_focus()
		and screen.rows.buttons.is_empty(), "core error and no partial results")
	Entry.Texts.language = "en"
	Entry.Texts._catalogues = original
	invalid.clear()
	key(KEY_ENTER)
	await until_true(func() -> bool: return screen.rows.buttons.size() == 2, "keyboard retries the list")
	check(paths.count(OFFER_QUERY + "de") == 1 and not retry.visible and not screen.get_node("%Message").visible,
		"successful retry stays in same negotiation")
	screen.player.text = "Still editing"
	invalid = "invalid".to_ascii_buffer()
	await until_true(func() -> bool: return retry.visible, "unreadable refresh")
	invalid.clear()
	pad(JOY_BUTTON_A)
	await until_true(func() -> bool: return screen.rows.buttons.size() == 2, "retry after a broken refresh")
	check(not screen.get_node("%Message").visible and screen.player.text == "Still editing",
		"retry restores the draft and removes the loading message")
	invalid = PackedByteArray([255])
	var broken := await entry._host.players()
	check(broken.get("error") == "invalid_players", "invalid UTF-8 rejected")
	invalid = " ".repeat(65537).to_ascii_buffer()
	var large := await entry._host.players()
	check(large.has("error"), "list size checked")
	await process_frame


func check_icons() -> void:
	setup()
	var image := Image.create_empty(4, 4, false, Image.FORMAT_RGB8)
	image.fill(Color.BLUE)
	var png := image.save_png_to_buffer()
	icons = {
		ICON + "png": {"mime": "image/png", "body": png},
		ICON + "webp": {"mime": "image/webp", "body": image.save_webp_to_buffer()},
		ICON + "wrong": {"mime": "text/plain", "body": png},
		ICON + "broken": {"mime": "image/png", "body": "invalid".to_ascii_buffer()},
		ICON + "large": {"mime": "image/png", "body": " ".repeat(262145).to_ascii_buffer()},
	}
	snapshot.players = []
	for id: String in ["png", "webp", "wrong", "broken", "large"]:
		snapshot.players.append(ALEX.merged({"id": id, "icon": ICON + id}, true))
	await start_list()
	var rows := entry._selection.rows
	await until_true(func() -> bool: return rows.buttons.png.portrait.visible and rows.buttons.webp.portrait.visible \
		and paths.has(ICON + "large"), "PNG and WebP loaded through host paths")
	await until_true(func() -> bool: return paths.count(LIST) >= 2, "next snapshot")
	for id: String in ["wrong", "broken", "large"]:
		check(paths.count(ICON + id) == 1 and not rows.buttons[id].portrait.visible, "omit " + id)
	check(paths.count(ICON + "png") == 1, "unchanged icon reused")


func check_older_link(path: String) -> void:
	var host := entry._host as Host
	var count := host.opened.size()
	entry._toggle_panel()
	await process_frame
	var fields := entry._panel.get_node("%ProfileFields") as Entry.SessionPanel.Fields
	entry._panel.show_page("advanced" if fields.categories else fields.SETTINGS)
	var row := fields.get_node_or_null("OtherPage") as Entry.SessionPanel.Fields.Row
	check(host.opened.size() == count, "Settings never opens the older page by itself")
	if path.is_empty():
		check(row == null or not row.visible, "no old link from an earlier offer")
	else:
		check(row != null and row.visible and row.group == "advanced" and fields.page_rows().back() == row,
			"older page last in Advanced")
		check(fields.categories or fields.get_children().any(func(node: Node) -> bool:
			return node is Label and node.visible and node.text == "Advanced"), "Advanced tab or heading")
		if row != null:
			var link := row.focus_target() as LinkButton
			check(link != null and link.text == "Open the older page", "older page link label")
			if link != null:
				link.grab_focus()
				pad(JOY_BUTTON_A)
				await process_frame
				check(host.opened.size() == count + 1 and host.opened.back() == host.origin + path,
					"gamepad opens only the offered host page")
	entry._toggle_panel()


func check_older_page() -> void:
	setup("Stored", true)
	var host := entry._host as Host
	offer.autoSeat = false
	offer.otherPage = "/old/Host_2-view/"
	offer.refusal = {"code": "picture-unsupported", "text": "No picture"}
	await entry._fetch(host)
	await until_true(func() -> bool: return entry._selection.visible, "older page offer refused")
	var screen := entry._selection
	var button := screen.get_node_or_null("%OtherPage") as Button
	check(button != null and button.is_visible_in_tree() and button.text == "Open the older page"
		and button.get_index() == screen.get_node("%Message").get_index() + 1,
		"older page button beside the picture refusal")
	check(host.opened.is_empty() and screen.get_node("%Retry").has_focus(), "no automatic browser launch")
	if button != null:
		button.pressed.emit()
		check(host.opened == [host.origin + offer.otherPage], "button opens the older page in the browser")
	await check_older_link(offer.otherPage)
	offer.otherPage = "//elsewhere"
	screen.get_node("%Retry").pressed.emit()
	await until_true(func() -> bool: return screen.visible, "next refused offer")
	check(button == null or not button.visible, "invalid path hides the previous button")
	await check_older_link("")
	offer.otherPage = "/"
	offer.erase("refusal")
	screen.get_node("%Retry").pressed.emit()
	await until_true(func() -> bool: return screen.visible or entry._hosts.visible, "offer without refusal")
	check(screen.visible and button != null and not button.visible, "no picture button for an unavailable seat")
	if screen.visible:
		await check_older_link("/")

	setup("Stored", true)
	offer.otherPage = "/previous"
	entry._toggle_panel()
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return not entry._offer.is_empty(), "offer while Settings is open")
	var fields := entry._panel.get_node("%ProfileFields") as Entry.SessionPanel.Fields
	entry._panel.show_page("advanced" if fields.categories else fields.SETTINGS)
	check(fields.has_node("OtherPage") and fields.get_node("OtherPage").is_visible_in_tree(),
		"Settings adds the link while open")
	entry._toggle_panel()
	await expect_join("Stored")
	socket.send_text(JSON.stringify({"type": "denied", "viewGeneration": joins[0].viewGeneration,
		"code": "picture-unsupported", "text": "Cannot stream"}))
	await until_true(func() -> bool: return entry._selection.visible, "picture denied over control")
	button = entry._selection.get_node_or_null("%OtherPage") as Button
	check(button != null and button.is_visible_in_tree(), "picture denial keeps the offer’s button")
	entry.return_to_hosts("")
	entry._toggle_panel()
	check(not fields.has_node("OtherPage"), "no older page on the hosts screen")
	entry._toggle_panel()


func check_refusals() -> void:
	for code: String in ["name-unknown", "place-taken", "picture-unsupported", "access-off", "future"]:
		for from_offer: bool in [true, false]:
			setup("Stored", true)
			var text := "Host says " + code
			var refusal := {"code": code, "text": text}
			var screen := entry._selection
			if from_offer:
				offer.autoSeat = false
				offer.refusal = refusal
			await entry._fetch(entry._host)
			if from_offer:
				await until_true(func() -> bool: return screen.visible or entry._hosts.visible, "refused offer")
				check(joins.is_empty() and paths == [OFFER], "no generation for a refused offer")
				offer.autoSeat = true
				offer.erase("refusal")
			else:
				await expect_join("Stored")
				if joins.is_empty():
					continue
				var denied := refusal.merged({"type": "denied", "viewGeneration": joins[0].viewGeneration})
				joins.clear()
				socket.send_text(JSON.stringify(denied))
			if code == "future":
				await until_true(func() -> bool: return entry._hosts.visible, "unknown refusal returns to hosts")
				check(entry._hosts._status.text == text, "unknown refusal keeps text")
				continue
			await until_true(func() -> bool: return screen.visible and not screen._loading, "show " + code)
			var message := screen.get_node("%Message") as Label
			if code == "place-taken":
				check(not message.visible and message.text.is_empty() and joins.is_empty(),
					"silent place-taken, from offer: %s" % from_offer)
			else:
				var expected := {"name-unknown": "No player has that name.",
					"access-off": "The host is not sharing this screen. Turn sharing on in the game on the host, or join as a player.",
					"picture-unsupported": "The picture could not be started. Try again. If it keeps happening, restart the game on the host."}
				check(message.text == expected[code] and joins.is_empty(), "explain " + code)
			match code:
				"name-unknown", "place-taken":
					check(screen.player.visible and screen.player.text == "Stored", "offer another name")
					if not from_offer:
						check(screen.rows.buttons.has("a"), "new list after denial")
					screen.player.text = "Replacement"
					screen.player.text_submitted.emit("Replacement")
					await expect_join("Replacement")
				"picture-unsupported":
					check(screen.get_node("%Retry").has_focus(), "picture can be retried")
					pad(JOY_BUTTON_A)
					await expect_join("Stored")
				"access-off":
					check(not screen.get_node("%Retry").visible, "access is checked automatically")
					await expect_join("Stored")
			check(paths.count(OFFER) == 2, "one new offer for " + code)


func check_taken_pick() -> void:
	for denial: String in ["place-taken", "name-unknown"]:
		setup("Stored")
		await start_list()
		var screen := entry._selection
		screen.automatic.button_pressed = true
		screen.rows.buttons["a"].pressed.emit()
		await expect_join("Alex", "a")
		snapshot.players.clear()
		socket.send_text(JSON.stringify({"type": "denied", "viewGeneration": joins[0].viewGeneration,
			"code": "place-taken", "text": "That place is taken."}))
		await until_true(func() -> bool: return joins.size() == 2 or screen.visible, "response to taken pick")
		check(joins.size() == 2 and joins[1].name == "Alex" and not joins[1].has("playerId")
			and not joins[1].has("seatId") and paths.count(LIST) == 1, "picked player retried once by name")
		if joins.size() != 2:
			continue
		socket.send_text(JSON.stringify({"type": "denied", "viewGeneration": joins[1].viewGeneration,
			"code": denial, "text": "Second refusal"}))
		await until_true(func() -> bool: return screen.visible and not screen._loading and screen.player.visible,
			"empty list after second refusal")
		var message := screen.get_node("%Message") as Label
		check(message.text == ("No player has that name." if denial == "name-unknown" else "")
			and message.visible == (denial == "name-unknown"), "only name-unknown is shown")
		check(screen.player.text == "Alex" and screen.automatic.button_pressed and joins.size() == 2
			and paths.count(OFFER) == 3 and paths.count(LIST) == 2, "no automatic join after the retry")


func check_access_return() -> void:
	setup()
	await start_list()
	entry._selection.rows.buttons["a"].pressed.emit()
	await expect_join("Alex", "a")
	var denied := {"type": "denied", "viewGeneration": joins[0].viewGeneration,
		"code": "access-off", "text": "Access off"}
	joins.clear()
	socket.send_text(JSON.stringify(denied))
	await until_true(func() -> bool: return entry._selection.visible, "access off after a row choice")
	await expect_join("Alex", "a")
	check(paths.count(LIST) == 1, "access returns without asking twice")


func check_switch(field: LineEdit, button: CheckButton, at: String, following: Control) -> void:
	var scale_y := button.get_global_transform().get_scale().y
	var target := button.get_global_rect()
	var icon := button.get_theme_icon("checked" if button.button_pressed else "unchecked")
	check(icon.get_width() <= button.get_theme_constant("icon_max_width"), "%s full-size switch" % at)
	var height := icon.get_height() * scale_y
	var top := target.get_center().y - height / 2 + button.get_theme_constant("check_v_offset") * scale_y
	var before := (top - field.get_global_rect().end.y) / scale_y
	check(absf(before - button.get_theme_constant("space_2", "Couch")) <= 1,
		"%s field to switch: %s units" % [at, before])
	var after := (following.get_global_rect().position.y - top - height) / scale_y
	var gap := button.get_theme_constant("space_4", "Couch")
	check(following.is_visible_in_tree() and after >= gap - 1 and (following is Label or after <= gap + 1),
		"%s switch to %s: %s units" % [at, following.name, after])
	check(button.size.y >= button.get_theme_constant("touch", "Couch")
		and target.position.y >= field.get_global_rect().end.y - 0.01
		and following.get_global_rect().position.y >= target.end.y - 0.01, "%s full switch target" % at)


func check_header(screen: Control, at: String) -> void:
	var title := screen.get_node("%Title") as Label
	var warning := screen.get_node("%LocalWarning") as Label
	var settings := screen.get_node("%Header/Settings") as Button
	var rect := warning.get_global_rect()
	var scale := title.get_global_transform().get_scale()
	var gap := (rect.position.x - title.get_global_rect().end.x) / scale.x
	check(absf(gap - title.get_theme_constant("space_2", "Couch")) < 1
		and title.size.x <= title.get_combined_minimum_size().x + 1, "%s warning next to title" % at)
	var safe := screen.get_node("SafeArea") as Control
	check(absf((rect.position.y - safe.get_global_rect().position.y) / scale.y
		- title.get_theme_constant("space_3", "Couch")) < 1, "%s starts at top" % at)
	check(warning.is_visible_in_tree() and warning.get_parent() == title.get_parent()
		and rect.position.x >= title.get_global_rect().end.x and rect.end.x <= settings.get_global_rect().position.x
		and absf(rect.get_center().y - title.get_global_rect().get_center().y) <= 1, "%s warning beside title" % at)
	check(title.get_line_count() == 1 and warning.get_line_count() == (2 if root.size.x < root.size.y else 1)
		and warning.get_visible_line_count() == warning.get_line_count()
		and warning.size.y <= settings.get_theme_constant("touch", "Couch"), "%s complete warning in header" % at)


func check_layout() -> void:
	setup("Alex")
	entry._hosts.saved_hosts.remember(entry._host.origin, "Fixture")
	entry.return_to_hosts("")
	check(entry._hosts.get_node("%Manual/Title").text == "Host address"
		and entry._hosts.get_node("%Player/Prompt").text == "Player name"
		and entry._hosts.get_node("%Saved/Title").text == "Saved hosts", "host page labels")
	for size: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = size
		await process_frame
		await process_frame
		check_switch(entry._hosts._player_name, entry._hosts._auto_join, "hosts at %s" % size,
			entry._hosts.get_node("%Saved/Title"))

	for count: int in [1, 8, 64]:
		setup()
		snapshot.nameEntry = count != 8
		snapshot.players = []
		for i: int in count:
			snapshot.players.append(ALEX.merged({"name": "M".repeat(64), "id": str(i)}, true))
		await start_list()
		var screen := entry._selection
		for size: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
			root.size = size
			await process_frame
			await process_frame
			var controls: Array[Control] = [screen.get_node("%Header/Settings")]
			var cancel := screen.get_node("%Cancel") as Button
			if snapshot.nameEntry:
				controls.append_array([screen.player, screen.automatic, screen.get_node("%Join"), cancel])
			controls.append_array(screen.rows.get_children())
			if not snapshot.nameEntry:
				controls.append_array([cancel, screen.automatic])
			var at := "%d players at %s" % [count, size]
			check_header(screen, at)
			var title := screen.get_node_or_null("%PlayersTitle") as Label
			check(title != null and title.is_visible_in_tree() == snapshot.nameEntry, "%s Players heading" % at)
			var prompt := screen.get_node_or_null("%Prompt") as Label
			check(prompt != null and prompt.is_visible_in_tree() == snapshot.nameEntry, "%s prompt visibility" % at)
			var scale_y := cancel.get_global_transform().get_scale().y
			var gap := screen.get_theme_constant("space_4", "Couch")
			if snapshot.nameEntry:
				check(prompt != null and prompt.text == "Player name" and prompt.theme_type_variation == &"CouchMutedLabel"
					and prompt.get_global_rect().end.y <= screen.player.get_global_rect().position.y
					and screen.player.accessibility_name == "Player name", "%s name label" % at)
				var join := screen.get_node("%Join") as Button
				check_switch(screen.player, screen.automatic, at, join)
				var join_gap := (cancel.get_global_rect().position.y - join.get_global_rect().end.y) / scale_y
				check(absf(join_gap - gap) < 1, "%s Join to Cancel: %s units" % [at, join_gap])
				if title != null:
					check(title.text == "Players" and title.theme_type_variation == &"CouchHeading"
						and title.get_global_rect().position.y - cancel.get_global_rect().end.y
						>= screen.get_theme_constant("space_6", "Couch") * scale_y - 1, "%s separate list" % at)
			if count > 1:
				var last := screen.rows.buttons[str(count - 1)].get_global_rect()
				var previous_row := screen.rows.buttons[str(count - 2)].get_global_rect()
				var row_gap := (last.position.y - previous_row.end.y) / scale_y
				check(absf(row_gap - gap) < 1, "%s spaced player rows" % at)
				if not snapshot.nameEntry:
					var after := (cancel.get_global_rect().position.y - last.end.y) / scale_y
					check(absf(after - 2 * row_gap) < 1,
						"%s last row to Cancel: %s units, row gap %s" % [at, after, row_gap])
			var area := (screen.get_node("SafeArea") as Control).get_global_rect().grow(1)
			var previous := controls[0]
			for next: Control in controls.slice(1):
				check(previous.find_next_valid_focus() == next and previous.find_valid_focus_neighbor(SIDE_BOTTOM) == next,
					"%s keyboard and pad from %s to %s" % [at, previous.name, next.name])
				var rect := next.get_global_rect()
				check(rect.position.x >= area.position.x and rect.end.x <= area.end.x
					and rect.position.y >= previous.get_global_rect().end.y - 1, "%s fits %s" % [at, next.name])
				previous = next
			check(screen.rows.buttons["0"].label.size.x > 0 and screen.rows.buttons["0"].size.y >= 44,
				"%s long name and touch target" % at)
	root.size = Vector2i(1280, 720)


func step_rows() -> Array[String]:
	var result: Array[String] = []
	for row: Node in entry._connecting._list.get_children():
		var parts := [row.get_node("Mark").state, row.get_node("Name").text, row.get_node("Time").text]
		result.append("|".join(parts.filter(func(part: String) -> bool: return not part.is_empty())))
	return result


func say(record: Dictionary) -> void:
	record.viewGeneration = int(joins[0].viewGeneration)
	socket.send_text(JSON.stringify(record))


## Starts the steps of a connect to the fixture host, with a clock of the test's own, and
## holds the player list back.
func held_steps(at: Array) -> void:
	setup()
	entry._connecting.clock = func() -> int: return at[0]
	entry._connecting.connecting_steps(true)
	hold_list = true
	entry._fetch(entry._host)
	await until_true(func() -> bool: return held != null, "the list is asked for")


func release_list() -> void:
	hold_list = false
	reply(held, LIST)
	held = null
	await until_true(func() -> bool: return entry._selection.visible, "the form comes with its list")


func join_as(player_name: String) -> void:
	entry._selection.player.text = player_name
	entry._selection.player.text_changed.emit(player_name)
	(entry._selection.get_node("%Join") as Button).pressed.emit()
	await until_true(func() -> bool: return joins.size() == 1, "one join")


## The steps before the form and after Join, in the view that the player sees.
func check_steps() -> void:
	var at := [0]
	await held_steps(at)
	var view := entry._connecting
	var cancel := view.get_node("%Cancel") as Button
	var title := view.get_node("%Message") as Label
	check(view.visible and not entry._selection.visible, "the form waits for its list")
	check(title.text == "Connecting to Fixture…" and not view._list.visible and cancel.has_focus(),
		"the title and Cancel come before the rows: %s %s %s" % [title.text, view._list.visible,
			root.gui_get_focus_owner()])
	var stand := cancel.get_global_rect()
	at[0] = 600
	view._render()
	await process_frame
	await process_frame
	check(view._list.visible and step_rows() == ["done|Reach the host|0 s", "running|Load the players|0 s"],
		"two rows before the form %s" % [step_rows()])
	check(view._spoken.text == "Load the players"
		and view._spoken.accessibility_live == AccessibilityServer.LIVE_POLITE, "the new step is read out")
	at[0] = 2600
	view._render()
	check(step_rows()[1] == "running|Load the players|2 s" and view._spoken.text == "Load the players",
		"the seconds count, and are not read out")
	check(not view._slow.visible, "no long-wait line yet")
	at[0] = 11000
	view._render()
	await process_frame
	await process_frame
	check(view._slow.visible and view._slow.text == "This can take up to a minute. Keep this app open.",
		"the long-wait line")
	check(cancel.get_global_rect() == stand, "Cancel stays %s %s" % [stand, cancel.get_global_rect()])
	await release_list()
	check(not view.is_stepping() and not view._slow.visible, "the steps end with the list")

	at[0] = 0
	view.still = false
	await join_as("Alex")
	check(view.is_stepping() and title.text == "Joining as Alex", "the title after Join")
	check(step_rows() == ["running|Ask the host for a seat|0 s", "waiting|Start your game on the host",
		"waiting|Enter the lobby", "waiting|Load the picture"], "four rows at once %s" % [step_rows()])
	check(view._list.get_child(0).get_node("Mark").is_processing(), "the ring turns")
	await process_frame
	await process_frame
	check(cancel.has_focus() and cancel.get_global_rect() == stand, "Cancel has the focus, where it stood")
	at[0] = 1000
	say({"type": "seat", "seatId": "one", "playerId": "assigned"})
	say({"type": "progress", "text": "Starting", "stage": "starting"})
	await until_true(func() -> bool: return step_rows().size() == 4 and step_rows()[1].begins_with("running"),
		"the host's stage")
	at[0] = 7000
	view._render()
	check(step_rows()[0] == "done|Ask the host for a seat|1 s"
		and step_rows()[1] == "running|Start your game on the host|6 s", "times %s" % [step_rows()])
	entry._attempt.opening.emit()
	check(step_rows()[2] == "done|Enter the lobby" and step_rows()[3] == "running|Load the picture|0 s",
		"the stream starts the last row %s" % [step_rows()])
	entry._attempt.submitted.emit()
	check(not view.visible and not view.is_stepping(), "the first picture ends the view")

	# A host that names no stage keeps its text in the first of two rows.
	await held_steps(at)
	at[0] = 0
	await release_list()
	view = entry._connecting
	view.still = true
	await join_as("Alex")
	check(not view._list.get_child(0).get_node("Mark").is_processing(), "with less motion the ring stands")
	say({"type": "seat", "seatId": "one", "playerId": "assigned"})
	say({"type": "progress", "text": "Starting your game."})
	await until_true(func() -> bool: return step_rows().size() == 2, "no middle rows")
	check(step_rows() == ["running|Starting your game.|0 s", "waiting|Load the picture"],
		"the host's text %s" % [step_rows()])

	# Escape leaves, before and after Join.
	for after: bool in [false, true]:
		await held_steps(at)
		if after:
			await release_list()
			await join_as("Alex")
		var event := InputEventKey.new()
		event.keycode = KEY_ESCAPE
		event.physical_keycode = KEY_ESCAPE
		press(event)
		await process_frame
		if after:
			check(entry._host == null and entry._hosts.visible and not entry._connecting.visible,
				"Escape cancels after Join")
		else:
			check(entry._host == null and entry._hosts.visible and not entry._connecting.visible
				and not entry._selection.visible, "Escape cancels before the form")
		hold_list = false
		held = null


## The app starts the steps itself, and keeps them out of a wait for access.
func check_steps_wired() -> void:
	for automatic: bool in [false, true]:
		setup("Alex", automatic)
		entry._end_connection()
		hold_list = true
		entry._connect_host("http://127.0.0.1:%d" % http.get_local_port(), "Fixture")
		var view := entry._connecting
		check(view.is_stepping(), "a connect shows its steps")
		# A join that follows the offer by itself asks for no list of players.
		check(view.is_stepping() and view._steps.list().size() == (1 if automatic else 2),
			"automatic %s: the steps before the form" % automatic)
		entry.return_to_hosts("")
		check(not view.is_stepping() and not view.visible, "Cancel ends the steps")
		hold_list = false
		held = null

	setup()
	entry._selection.refused(entry._hosts.settings, entry._host, "access-off", "Not shared.")
	entry._retry_offer()
	check(entry._connecting.visible and not entry._connecting.is_stepping(), "a wait for access stays quiet")


## Settings opened and closed while the list loads leaves the form waiting for its list, and
## the join that follows an empty list still happens.
func check_steps_under_settings() -> void:
	for empty: bool in [true, false]:
		setup("Alex")
		if empty:
			snapshot.players = []
		var view := entry._connecting
		view.connecting_steps(true)
		hold_list = true
		entry._fetch(entry._host)
		await until_true(func() -> bool: return held != null, "the list is asked for")
		var asked := paths.count(LIST)
		entry._toggle_panel()
		entry._toggle_panel()
		# A second request for the list would arrive within these frames.
		for frame: int in 10:
			await process_frame
		check(paths.count(LIST) == asked, "empty %s: the list is asked for once" % empty)
		check(view.is_stepping() and not entry._selection.visible,
			"empty %s: the steps go on after Settings, without the form" % empty)
		hold_list = false
		reply(held, LIST)
		held = null
		if empty:
			await expect_join("Alex")
			check(not entry._selection.visible, "no form for an empty list")
		else:
			await until_true(func() -> bool: return entry._selection.visible, "the form comes with its list")
			await process_frame
			check(not view.is_stepping() and joins.is_empty() and entry._selection.rows.buttons.size() == 2,
				"the form once, with its list")


## Try again, a choice made again and a change of layer each ask for a new offer. Its steps
## run until the player list is there.
func check_steps_new_offer() -> void:
	# Try again for a join that has a name.
	setup("Alex", true)
	var view := entry._connecting
	var at := [0]
	view.clock = func() -> int: return at[0]
	await entry._fetch(entry._host)
	await expect_join("Alex")
	socket.send_text(JSON.stringify({"type": "denied", "viewGeneration": joins[0].viewGeneration,
		"code": "picture-unsupported", "text": "No picture"}))
	await until_true(func() -> bool: return entry._selection.visible, "picture denied")
	joins.clear()
	(entry._selection.get_node("%Retry") as Button).pressed.emit()
	var ids := []
	if view.is_stepping():
		ids = view._steps.list().map(func(row: Dictionary) -> String: return row.id)
	check(ids == ["reach"] and not entry._selection.visible, "one row after Try again %s" % [ids])
	await until_true(func() -> bool: return view.is_stepping() and step_rows().size() == 4, "the join list")
	await expect_join("Alex")

	# A name that no player has is chosen again.
	setup()
	await start_list()
	view = entry._connecting
	view.clock = func() -> int: return at[0]
	await join_as("Alex")
	at[0] = 0
	hold_list = true
	socket.send_text(JSON.stringify({"type": "denied", "viewGeneration": joins[0].viewGeneration,
		"code": "name-unknown", "text": "Host refusal"}))
	await until_true(func() -> bool: return held != null, "the new list is asked for")
	at[0] = 600
	if view.is_stepping():
		view._render()
	check(view.is_stepping() and step_rows() == ["done|Reach the host|0 s", "running|Load the players|0 s"]
		and not entry._selection.visible, "both rows until the list %s" % [step_rows()])
	var shown := [0]
	entry._selection.visibility_changed.connect(func() -> void:
		if entry._selection.visible:
			shown[0] += 1)
	await release_list()
	var message := entry._selection.get_node("%Message") as Label
	check(shown[0] == 1 and not view.is_stepping() and entry._selection.rows.buttons.size() == 2
		and message.visible and message.text == "No player has that name.",
		"the form once, with its list and the reason: %d %s" % [shown[0], message.text])
	for frame: int in 10:
		await process_frame
	check(joins.size() == 1, "no join by itself")

	# The layer changes while the first list loads. An empty one does not join by itself.
	at[0] = 0
	await held_steps(at)
	view = entry._connecting
	entry._hosts.settings.session_name = "Alex"
	snapshot.players = []
	at[0] = 600
	view._render()
	var first := held
	held = null
	var offers := paths.count(OFFER)
	entry._toggle_panel()
	entry._hosts.settings.save_extra_controls(not entry._hosts.settings.extra_controls)
	entry._toggle_panel()
	check(view.is_stepping() and not entry._selection.visible, "the steps go on through a change of layer")
	await until_true(func() -> bool: return held != null, "the list of the new offer is asked for")
	check(paths.count(OFFER) == offers + 1 and view.is_stepping() and step_rows().size() == 2
		and not entry._selection.visible, "rows and no form through the new offer %s" % [step_rows()])
	first.disconnect_from_host()
	await release_list()
	for frame: int in 10:
		await process_frame
	check(not view.is_stepping() and joins.is_empty() and entry._selection.player.is_visible_in_tree(),
		"an empty list shows the form and sends no join")


## Try again after a join for a seat timed out joins without a list, whatever the setting.
func check_steps_seat_retry() -> void:
	setup("Alex")
	entry.return_to_hosts("")
	var origin := "http://127.0.0.1:%d" % http.get_local_port()
	entry._way._seat_retry = {"origin": origin, "seat": "one", "player": "Alex", "layer": ""}
	entry._hosts.retrying = true
	entry._connect_host(origin, "Fixture")
	var view := entry._connecting
	var ids: Array = view._steps.list().map(func(row: Dictionary) -> String: return row.id)
	check(entry._joining_as == "Alex" and ids == ["reach"], "one row for a join by seat %s" % [ids])
	entry.return_to_hosts("")
	entry._hosts.retrying = false


func run() -> void:
	root.size = Vector2i(1280, 720)
	await check_layout()
	await check_names()
	await check_rows()
	await check_exact_name()
	await check_drafts()
	await check_refresh()
	await check_focus_after_move()
	await check_languages()
	await check_errors()
	await check_icons()
	await check_older_page()
	await check_refusals()
	await check_taken_pick()
	await check_access_return()
	await check_steps()
	await check_steps_wired()
	await check_steps_under_settings()
	await check_steps_seat_retry()
	await check_steps_new_offer()
	entry.free()
	http.stop()
	control.stop()
	print("Session players: %d passed, %d failed" % [passed, failed])
	quit(int(failed != 0))
