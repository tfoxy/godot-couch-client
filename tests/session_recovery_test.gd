extends "res://session_players_test.gd"
## A real offer, control socket and core. The clock advances between replies,
## and the rendered suite checks the actual texture at each frame.

const PROFILE := '{"schema":1,"settings":[],"presets":[],"actions":[],"seats":[{"id":"02","label":"Second"}],"gestures":{"peek":true,"drag":true,"scroll":true}}'
const Transport = preload("res://session_transport_test.gd")

class Clock extends Entry.ConnectionCheck.Services:
	var now := 100000

	func now_ms() -> int:
		return now


class RecoveryHost extends Host:
	var with_aspect := false
	var installed: Array

	func start(wanted: Array = ["stream"], preference: String = "C", current := Callable()) -> Dictionary:
		installed = wanted.duplicate()
		if with_aspect:
			wanted.append("aspect")
		return await super.start(wanted, preference, current)

	func create_view(_timeout := 0) -> View:
		return Transport.FakeView.new({} as Dictionary[String, String])


var clock := Clock.new()
var hold_offer := false
var unavailable := false


func make_host(origin: String) -> Host:
	return RecoveryHost.new(origin)


# Try again creates a regular host with HTTP and control on the same port.
func _process(delta: float) -> bool:
	if is_instance_valid(entry) and entry._attempt != null and not entry._host is Host \
			and http.is_connection_available():
		socket = WebSocketPeer.new()
		socket.accept_stream(http.take_connection())
	return super(delta)


func reply(peer: StreamPeerTCP, path: String) -> void:
	if path == OFFER and (unavailable or hold_offer):
		paths.append(path)
		if hold_offer:
			held = peer
		else:
			peer.put_data("HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\n\r\n".to_ascii_buffer())
		return
	super(peer, path)


func advance(ms: int) -> void:
	clock.now += ms
	await process_frame
	await process_frame


func send(record: Dictionary) -> void:
	record.viewGeneration = joins.back().viewGeneration
	socket.send_text(JSON.stringify(record))


func submit() -> void:
	var attempt := entry._attempt
	attempt.event({"type": "submitted", "displayedRevision": 5})
	attempt.displayed = true
	attempt.submitted.emit()


func stream(id := "a") -> void:
	send({"type": "attempt", "attemptId": "fixture"})
	send({"type": "seat", "seatId": "01", "playerId": id})
	send({"type": "access", "allowed": true})
	var base := "/render-stream/" + "a".repeat(32)
	send({"type": "stream", "presentationRevision": 5, "descriptor": {
		"protocol": 24, "url": base + "/ws", "resourceBase": base,
		"token": "fixture", "presentation": [1280, 720]}})
	await until_true(func() -> bool: return entry._attempt != null and entry._attempt.view != null,
		"host assigns a player and a stream")
	check(entry._attempt.player_id == id and entry._attempt.allowed, "player ID from seat")


func prepare(manual := false, aspect := false) -> void:
	setup("Alex", true)
	entry.check_services = clock
	entry._host_name = "Fixture"
	inputs.clear()
	hold_offer = false
	unavailable = false
	var host := entry._host as RecoveryHost
	host.with_aspect = aspect
	offer.aspect = true
	if manual:
		entry._hosts.settings.extra_controls = true
		offer.layers.append({"layer": "B", "features": [{"id": "controls", "label": "Extra controls"}],
			"fallback": "Live view only", "requires": ["profile", "movement"],
			"schema": 1, "bytes": PROFILE.length(), "sha256": PROFILE.sha256_text()})
		icons["/client/session/profile.json?minor=1"] = {"body": PROFILE.to_utf8_buffer(), "mime": "application/json"}


func play(manual := false, aspect := false) -> void:
	prepare(manual, aspect)
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "first join")
	check("aspect" not in (entry._host as RecoveryHost).installed and not joins[0].has("aspect"), "no shipped aspect or shape")
	await stream()
	submit()
	check(entry._playing, "first picture submitted")


func lose() -> void:
	socket.close()
	await until_true(func() -> bool: return entry._attempt == null, "control connection closed")


func check_loss() -> void:
	await play()
	var old := entry._attempt
	entry._hosts.settings.session_name = "Next time"
	await lose()
	await advance(499)
	check(joins.size() == 1 and not entry._way.visible and entry._button.visible, "quiet for half a second")
	await advance(1)
	await until_true(func() -> bool: return joins.size() == 2, "new generation after link loss")
	check(joins[1].get("playerId") == "a" and joins[1].name == "Alex",
		"lost connection asks for the assigned player before trying the original name")
	check(entry._way.visible and entry._way.get_node("%Cancel").has_focus(), "recovery offers Leave")
	await stream("b")
	check(old._done and not old.allowed and entry._way.retained == old and not entry._playing
		and old._viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED, "keep only the closed picture")
	key(KEY_P)
	await advance(1)
	check(inputs.is_empty(), "no input between submissions even with access")
	submit()
	await advance(1)
	check(not is_instance_valid(old) and entry._playing and not entry._way.visible, "swap on submission")
	await lose()
	await advance(500)
	await until_true(func() -> bool: return joins.size() == 3, "repeated loss")
	check(joins[2].get("playerId") == "b", "latest assignment supersedes the requested player")


func check_reload() -> void:
	await play()
	unavailable = true
	await lose()
	for delay: int in [500, 1000, 2000, 2000]:
		var before := paths.size()
		await advance(delay - 1)
		check(paths.size() == before, "wait %d ms" % delay)
		await advance(1)
		await until_true(func() -> bool: return paths.size() == before + 1 and entry._check == null,
			"retry after %d ms" % delay)
	unavailable = false
	offer.erase("players")
	await advance(2000)
	await until_true(func() -> bool: return joins.size() == 2, "host returned without players")
	check(joins[1].name == "Alex" and not joins[1].has("playerId"), "legacy host joins by name")


func check_ending() -> void:
	await play(false, true)
	var reasons: Array[String] = []
	entry._attempt.closed.connect(func(reason: String, _text: String) -> void: reasons.append(reason))
	send({"type": "ending", "reason": "presentation"})
	await until_true(func() -> bool: return joins.size() == 2, "immediate presentation attempt")
	check(reasons == ["presentation"] and joins[1].get("playerId") == "a", "core handled ending")
	await advance(1999)
	check(not entry._way.visible and not entry._connecting.visible, "presentation stays undimmed")
	await advance(1)
	check(entry._way.visible and entry._way.get_node("%Message").text == "Reconnecting…", "two second delay")
	entry._way.get_node("%Cancel").pressed.emit()
	await advance(30000)
	check(entry._hosts.visible and entry._host == null and joins.size() == 2, "Leave stops recovery")


func check_taken() -> void:
	for denial: String in ["name-unknown", "place-taken"]:
		await play()
		entry._hosts.settings.session_name = "Next time"
		await lose()
		await advance(500)
		await until_true(func() -> bool: return joins.size() == 2, "attempt by player ID")
		send({"type": "denied", "code": "place-taken", "text": "Moved"})
		await until_true(func() -> bool: return joins.size() == 3, "attempt by name")
		check(joins[2].name == "Alex" and not joins[2].has("playerId"), "no ID after a taken place")
		send({"type": "denied", "code": denial, "text": "Choose again"})
		await selection("Choose again" if denial == "name-unknown" else "", 3)
	await play()
	await lose()
	offer.autoSeat = false
	offer.refusal = {"code": "place-taken", "text": "Moved"}
	await advance(500)
	await until_true(func() -> bool: return entry._selection.visible, "both offers refused")
	check(paths.count(OFFER) == 3 and joins.size() == 1 and entry._selection.player.visible
		and not entry._selection.get_node("%Message").visible, "one silent offer retry before the name form")
	await play()
	await lose()
	offer.erase("players")
	await advance(500)
	await until_true(func() -> bool: return joins.size() == 2, "rejoined older host by name")
	send({"type": "denied", "code": "place-taken", "text": "Moved"})
	await until_true(func() -> bool: return entry._selection.visible or joins.size() > 2, "older host refused")
	check(joins.size() == 2 and entry._selection.player.is_visible_in_tree()
		and not entry._selection.get_node("%Message").visible, "a name-only join never retries a stale ID")


func selection(text: String, count: int) -> void:
	await until_true(func() -> bool: return entry._selection.visible and entry._selection.rows.buttons.has("a"),
		"player selection after " + text)
	check(entry._selection.get_node("%Message").text == text and not entry._way.active
		and joins.size() == count and entry._selected_seat.is_empty(), "no silent reassignment, expected '%s'" % text)


func edit_settings_name(value: String) -> LineEdit:
	entry._toggle_panel()
	await process_frame
	await process_frame
	var field := entry._panel.get_node("%ProfileFields/SessionName").control as LineEdit
	field.grab_focus()
	field.edit()
	field.text = value
	check(field.has_focus(), "editing the name in Settings")
	return field


func check_close_while_typing() -> void:
	for hosts: bool in [true, false]:
		for action: String in ["Back", "Escape", "B"]:
			Entry.PlayerSettings.new().save_session_name("Alex")
			setup("Alex", hosts)
			var origin := entry._host.origin
			if hosts:
				entry.return_to_hosts("")
			else:
				await start_list()
			await edit_settings_name("Sam")
			match action:
				"Back": entry.propagate_notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
				"Escape": key(KEY_ESCAPE)
				"B": pad(JOY_BUTTON_B)
			await process_frame
			var field := entry._hosts._player_name if hosts else entry._selection.player
			var at := ("Hosts" if hosts else "player selection") + " after " + action
			check(not entry._panel.visible and field.is_visible_in_tree() and field.text == "Sam",
				at + " shows the new name")
			if hosts:
				entry._hosts._select(origin, "Fixture")
			else:
				entry._selection.get_node("%Join").pressed.emit()
			await expect_join("Sam")
			check(Entry.PlayerSettings.new().session_name == "Sam", at + " keeps the new name on join")


func check_access() -> void:
	Entry.PlayerSettings.new().save_session_name("Alex")
	await play()
	await lose()
	offer.autoSeat = false
	offer.refusal = {"code": "access-off", "text": "Please wait"}
	await advance(500)
	var notice := entry._way.get_node("SafeArea/Margin/Center/Notice") as Label
	await until_true(func() -> bool: return notice.is_visible_in_tree(), "access off")
	check(notice.text == "Please wait" and entry._way.retained != null, "host message over last picture")
	var field := await edit_settings_name("Sa")
	offer.refusal.text = "Still waiting"
	await advance(1999)
	check(paths.count(OFFER) == 2, "no early access request")
	await advance(1)
	await until_true(func() -> bool: return notice.text == "Still waiting", "second access refusal")
	check(entry._panel.visible and is_instance_valid(field) and field.has_focus() and field.text == "Sa",
		"access refusal leaves the edit open and focused")
	check(Entry.PlayerSettings.new().session_name == "Alex", "access refusal does not save a partial name")
	offer.autoSeat = true
	offer.erase("refusal")
	await advance(1999)
	check(paths.count(OFFER) == 3, "another two seconds between access requests")
	await advance(1)
	await until_true(func() -> bool: return joins.size() == 2, "access back")
	check(joins[1].get("playerId") == "a" and not notice.visible, "keep identity through access loss")
	await stream()
	submit()
	check(entry._playing and not entry._way.active, "play resumes when access returns")


func check_leave() -> void:
	await play()
	await lose()
	pad(JOY_BUTTON_B)
	await advance(30000)
	check(entry._hosts.visible and joins.size() == 1 and paths.count(OFFER) == 1, "Back during quiet delay")
	await play()
	await lose()
	hold_offer = true
	await advance(500)
	await until_true(func() -> bool: return held != null, "pending offer before Leave")
	entry._way.get_node("%Cancel").pressed.emit()
	await advance(30000)
	check(entry._hosts.visible and entry._host == null and joins.size() == 1, "Leave cancels pending offer")
	held = null


func check_pending_leave() -> void:
	for timeout: bool in [true, false]:
		await play()
		key(KEY_ESCAPE)
		var question := entry._panel.confirmation
		check(question.visible and not entry._panel.visible, "Leave asked directly from play")
		await lose()
		if timeout:
			await advance(30000)
			var retry := entry._hosts.get_node("%RetryHost") as Button
			check(entry._hosts.visible and retry.has_focus() and not question.visible,
				"no Leave question over Try again on Hosts")
			hold_offer = true
			var before := paths.count(OFFER)
			key(KEY_ENTER)
			await until_true(func() -> bool: return held != null, "Enter retries the timed out host")
			check(paths.count(OFFER) == before + 1, "Enter requests exactly one offer")
			held = null
		else:
			await advance(500)
			await until_true(func() -> bool: return joins.size() == 2, "rejoin with Leave pending")
			await stream()
			submit()
			check(not question.visible and entry._button.is_visible_in_tree(),
				"new picture restores Settings without the Leave question")


func check_timeout() -> void:
	await play()
	var origin := entry._host.origin
	hold_offer = true
	await lose()
	await advance(500)
	await until_true(func() -> bool: return held != null, "offer pending")
	entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	await advance(60000)
	check(entry._suspended and entry._way.retained != null and paths.count(OFFER) == 2,
		"background stops requests and deadline")
	held = null
	entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	await until_true(func() -> bool: return held != null, "resume with a fresh offer")
	await advance(29499)
	check(entry._way.active, "wait the full 30 seconds")
	await advance(1)
	var retry := entry._hosts.get_node("%RetryHost") as Button
	check(entry._hosts.visible and retry.has_focus() and "30 seconds" in entry._hosts._status.text,
		"timeout returns to hosts with Try again")
	retry.pressed.emit()
	check(entry._host != null and entry._host.origin == origin, "retry at the same origin")
	entry._leave()
	await advance(30000)
	check(entry._hosts.visible and joins.size() == 1 and not retry.visible, "no stale join after leaving")
	held = null


func request_seat() -> void:
	await play(true)
	send({"type": "choices", "revision": 1, "actions": [], "seats": ["02"]})
	var attempt := entry._attempt
	await until_true(func() -> bool: return not attempt.profile.choices.is_empty(), "available seat")
	check(attempt.select("seat", "02", 1), "seat requested")
	await until_true(func() -> bool: return inputs.size() == 1, "seat sent")


func check_seat_retry() -> void:
	for action: String in ["retry", "help", "fresh"]:
		await request_seat()
		var origin := entry._host.origin
		hold_offer = true
		await lose()
		await until_true(func() -> bool: return held != null, "lost seat request waits for offer")
		await advance(30000)
		held = null
		var retry := entry._hosts.get_node("%RetryHost") as Button
		check(retry.is_visible_in_tree() and entry._hosts.settings.auto_join, "manual switch timed out")
		entry._hosts._player_name.text = "Next"
		hold_offer = action == "help"
		if action == "fresh":
			entry._hosts._select(origin, "Fixture")
			await until_true(func() -> bool: return joins.size() == 2, "fresh pick after timeout")
			check(not joins[1].has("seatId") and joins[1].name == "Next", "fresh pick drops the manual seat")
			continue
		retry.pressed.emit()
		if action == "help":
			await until_true(func() -> bool: return held != null, "retry waits for offer")
			entry._explain({"code": "unknown", "certain": false, "origin": origin, "check": {}}, entry._epoch)
			held = null
			hold_offer = false
			entry._help.get_node("%Retry").pressed.emit()
		await until_true(func() -> bool: return joins.size() == 2, "retry sends one join")
		check(joins[1].get("seatId") == "02" and not joins[1].has("playerId")
			and joins[1].name == "Alex" and joins[1].layer == "B",
			"retry preserves manual seat (%s), got %s" % [action, joins[1]])
		entry._leave()
		entry._hosts.host_selected.emit(origin, "Fixture")
		await until_true(func() -> bool: return joins.size() == 3, "fresh pick after Leave")
		check(not joins[2].has("seatId") and joins[2].name == "Next", "fresh host pick forgets the seat")


func check_picture_timeout() -> void:
	prepare()
	offer.otherPage = "/old"
	await entry._fetch(entry._host)
	await expect_join("Alex")
	await stream()
	submit()
	await check_older_link("/old")
	entry._panel.unload()
	entry._toggle_panel()
	await process_frame
	await process_frame
	var row := entry._panel.get_node_or_null("%ProfileFields/OtherPage") as Entry.SessionPanel.Fields.Row
	check(row != null and row.focus_target().has_focus(), "reopening Settings restores the link")
	entry._toggle_panel()
	await lose()
	offer.otherPage = "/fallback"
	await advance(500)
	await until_true(func() -> bool: return joins.size() == 2, "rejoin before missed picture")
	await stream()
	entry._attempt._deadline = 0
	await advance(1)
	var screen := entry._selection
	var button := screen.get_node_or_null("%OtherPage") as Button
	check(not entry._way.active and screen.visible and button != null and button.visible
		and screen.get_node("%Message").text == "The picture did not start in time.",
		"missed first picture offers the older page and stops recovery")
	await advance(3000)
	check(paths.count(OFFER) == 2, "no automatic retry on picture timeout with an older page")
	if screen.visible:
		await check_older_link("/fallback")
		offer.erase("otherPage")
		screen.get_node("%Retry").pressed.emit()
		await until_true(func() -> bool: return joins.size() == 3, "manual retry after missed picture")
		await stream()
		entry._attempt._deadline = 0
		await advance(1)
		check(entry._hosts.visible, "without an older page a timeout still returns to hosts")


func check_answered() -> void:
	for kind: String in ["progress", "stream", "interrupted"]:
		await play()
		await lose()
		await advance(500)
		await until_true(func() -> bool: return joins.size() == 2, "recovery join before " + kind)
		var attempt := entry._attempt
		if kind == "stream":
			await advance(28500)
			await stream()
			await advance(6000)
		else:
			send({"type": "progress", "text": "Starting the game"})
			await until_true(func() -> bool: return attempt._deadline == attempt._started + attempt.JOIN_MS,
				"progress sets the attempt deadline")
			check(entry._way.visible and entry._way.get_node("%Message").text == "Starting the game",
				"show recovery progress over the retained picture")
			await advance(45000)
		check(entry._way.active and entry._attempt == attempt and entry._way.retained != null,
			"answered recovery keeps the phase deadline after " + kind)
		if not entry._way.active:
			continue
		if kind == "interrupted":
			hold_offer = true
			await lose()
			await advance(1000)
			await until_true(func() -> bool: return held != null, "silent after progress")
			check(entry._way.get_node("%Message").text == "Reconnecting…", "clear old progress")
			await advance(28499)
			check(entry._way.active, "resume the remaining time after progress")
			await advance(1)
			check(entry._hosts.visible and not entry._way.active, "silent host still times out")
			held = null
			continue
		if kind == "progress":
			await stream()
		submit()
		check(entry._playing and not entry._way.active, "later submission after " + kind)


func disable_extra() -> void:
	entry._toggle_panel()
	entry._panel.show_page("controls")
	var row := entry._panel.get_node("%ProfileFields/ExtraControls") as Entry.SessionPanel.Fields.Row
	(row.control as Button).button_pressed = false
	check(entry._hosts.settings.preferred_layer() == "C", "saved live view only")


func check_pending_layer() -> void:
	prepare(true)
	entry._hosts.settings.auto_join = false
	await start_list()
	entry._selection.rows.buttons["b"].pressed.emit()
	await until_true(func() -> bool: return joins.size() == 1, "confirmed player before Settings")
	disable_extra()
	entry._toggle_panel()
	await until_true(func() -> bool: return entry._hosts.visible or joins.size() == 2, "layer change settled")
	check(not entry._hosts.visible and paths.count(OFFER) == 2 and joins.size() == 2
		and joins[0].layer == "B" and joins[1].layer == "C" and joins[1].name == "Sam"
		and joins[1].get("playerId") == "b", "pending join restarts with the confirmed player at C")


func check_forced_close() -> void:
	for cause: String in ["loss", "submission", "downgrade"]:
		if cause == "submission":
			prepare(true)
			await entry._fetch(entry._host)
			await until_true(func() -> bool: return joins.size() == 1, "initial join at B")
			await stream()
			disable_extra()
			submit()
			check(entry._way.active, "submission applies the layer change by reconnecting")
			if not entry._way.active:
				continue
		else:
			await play(true)
			if cause == "downgrade":
				entry._attempt.fallback()
				entry._toggle_panel()
				check(entry._hosts.settings.preferred_layer() != "C", "runtime downgrade only")
			else:
				disable_extra()
			await lose()
		await advance(500)
		await until_true(func() -> bool: return joins.size() == 2, "rejoin after " + cause)
		check(joins[1].layer == "C" and not entry._panel.visible, "layer C after " + cause)
		await stream()
		submit()
		check(entry._playing and entry._attempt.profile == null, "playing at C after " + cause)


func check_unconfirmed_layer(empty: bool) -> void:
	prepare(true)
	entry._hosts.settings.auto_join = false
	await start_list()
	var screen := entry._selection
	screen.player.text = "Draft"
	screen.automatic.button_pressed = true
	if empty:
		snapshot.players.clear()
	disable_extra()
	entry._toggle_panel()
	await until_true(func() -> bool: return (paths.count(LIST) == 2 and not screen._loading) or not joins.is_empty(),
		"new offer after changing the layer on selection")
	check(screen.visible and joins.is_empty() and screen.player.text == "Draft" and screen.automatic.button_pressed,
		"automatic join waits for the next host pick")
	if screen.visible:
		screen.get_node("%Join").pressed.emit()
		await expect_join("Draft")


func check_manual() -> void:
	for mode: String in ["interrupted", "denied", "place-taken", "refused", "downgraded", "stream only"]:
		await request_seat()
		if mode == "interrupted":
			await lose()
		else:
			if mode == "stream only":
				offer.layers.resize(1)
			send({"type": "result", "requestId": inputs[0].requestId, "hostFrame": 1,
				"outcome": "refused" if mode == "refused" else "ok"})
		if mode in ["refused", "stream only"]:
			await selection(Entry.Attempt.SEAT_UNAVAILABLE, 1)
			continue
		await until_true(func() -> bool: return joins.size() == 2, "seat join after " + mode)
		check(joins[1].get("seatId") == "02" and not joins[1].has("playerId") and joins[1].name == "Alex",
			"manual seat only after " + mode)
		if mode == "denied":
			send({"type": "denied", "text": "Not available"})
			await selection("Not available", 2)
		elif mode == "place-taken":
			send({"type": "denied", "code": mode, "text": "That place is taken."})
			await selection(Entry.Attempt.SEAT_UNAVAILABLE, 2)
		elif mode == "downgraded":
			entry._attempt.fallback()
			await selection(Entry.Attempt.SEAT_UNAVAILABLE, 2)
		else:
			await stream("b")
			submit()
			await lose()
			await advance(500)
			await until_true(func() -> bool: return joins.size() == 3, "manual place on later loss")
			check(joins[2].get("seatId") == "02" and not joins[2].has("playerId"), "manual place persists")


func run() -> void:
	await check_loss()
	await check_reload()
	await check_ending()
	await check_taken()
	await check_close_while_typing()
	await check_access()
	await check_leave()
	await check_pending_leave()
	await check_timeout()
	await check_manual()
	await check_seat_retry()
	await check_picture_timeout()
	await check_answered()
	await check_pending_layer()
	await check_forced_close()
	await check_unconfirmed_layer(false)
	await check_unconfirmed_layer(true)
	entry.free()
	http.stop()
	control.stop()
	print("Session recovery: %d passed, %d failed" % [passed, failed])
	quit(int(failed != 0))
