extends "res://session_players_test.gd"
## A real offer, control socket and core. The clock advances between replies,
## and the rendered suite checks the actual texture at each frame.

const PROFILE := '{"schema":1,"settings":[],"presets":[],"actions":[],"seats":[{"id":"02","label":"Second"}],"gestures":{"peek":true,"drag":true,"scroll":true}}'
const Transport = preload("res://session_transport_test.gd")

class Clock extends Entry.ConnectionCheck.Services:
	var now := 100000

	func now_ms() -> int:
		return now


class Screen extends Entry.Display:
	var keyboard := false
	var field := true
	var landscape := false

	func hold_landscape(on: bool) -> void:
		landscape = on

	func screen_size(_window: Window) -> Vector2i:
		return Vector2i(1920, 1080)

	func keyboard_visible() -> bool:
		return keyboard

	func typing(_viewport: Viewport) -> bool:
		return field


class RecoveryHost extends Host:
	## Inspect a real receiver before connecting. The scripted transport uses the stand-in below.
	func receiver() -> View:
		return super.create_view()

	func create_view(_timeout := 0) -> View:
		var view := Transport.FakeView.new({} as Dictionary[String, String])
		view.backing_scale = picture_resolution
		return view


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


func stream(id := "a", allowed := true, width := 1280) -> void:
	send({"type": "attempt", "attemptId": "fixture"})
	send({"type": "seat", "seatId": "01", "playerId": id})
	send({"type": "access", "allowed": allowed})
	var base := "/render-stream/" + "a".repeat(32)
	send({"type": "stream", "presentationRevision": 5, "descriptor": {
		"protocol": 24, "url": base + "/ws", "resourceBase": base,
		"token": "fixture", "presentation": [width, 720]}})
	await until_true(func() -> bool: return entry._attempt != null and entry._attempt.view != null,
		"host assigns a player and a stream")
	check(entry._attempt.player_id == id and entry._attempt.allowed == allowed, "player ID and access from host")


func prepare(manual := false) -> void:
	setup("Alex", true)
	entry.check_services = clock
	entry.display = Screen.new()
	entry._host_name = "Fixture"
	inputs.clear()
	hold_offer = false
	unavailable = false
	offer.aspect = true
	if manual:
		entry._hosts.settings.extra_controls = true
		offer.layers.append({"layer": "B", "features": [{"id": "controls", "label": "Extra controls"}],
			"fallback": "Live view only", "requires": ["profile", "movement"],
			"schema": 1, "bytes": PROFILE.length(), "sha256": PROFILE.sha256_text()})
		icons["/client/session/profile.json?minor=1"] = {"body": PROFILE.to_utf8_buffer(), "mime": "application/json"}


func play(manual := false) -> void:
	prepare(manual)
	await start_play()


func start_play() -> void:
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "first join")
	await stream()
	submit()
	check(entry._playing, "first picture submitted")


func lose() -> void:
	socket.close()
	await until_true(func() -> bool: return entry._attempt == null, "control connection closed")


func check_loss(manual: bool) -> void:
	prepare(manual)
	entry._hosts.settings.picture_resolution = 0.75
	entry._hosts.settings.moving_particles = true
	entry._hosts.settings.moving_background = true
	await start_play()
	var old := entry._attempt
	var initial := (old.host as RecoveryHost).receiver()
	check(initial.live_client().request_background and not initial.static_background and not initial.static_particles,
			"request the background before connecting even when motion is on")
	check(initial.backing_scale == 0.75 and old.view.backing_scale == 0.75
		and (old.profile != null) == manual, "the chosen resolution reaches the initial receiver with profile %s" % manual)
	initial.free()
	entry._toggle_panel()
	var resolution := entry._panel.get_node("%ProfileFields/PictureResolution") as Entry.SessionPanel.Fields.Row
	resolution._buttons[2].pressed.emit()
	check(old.view.backing_scale == 0.5 and resolution._buttons[2].button_pressed
		and Entry.PlayerSettings.new().picture_resolution == 0.5 and inputs.is_empty(),
		"resolution changes during play, saves and sends no host input")
	var particles := entry._panel.get_node("%ProfileFields/MovingParticles").control as Button
	var background := entry._panel.get_node("%ProfileFields/MovingBackground").control as Button
	particles.button_pressed = false
	check(old.view.static_particles and not old.view.static_background and not old.view.static_shaders,
			"only particles stop on the playing receiver")
	background.button_pressed = false
	particles.button_pressed = true
	check(not old.view.static_particles and old.view.static_background and not old.view.static_shaders,
			"particles can resume while the background stays still")
	background.button_pressed = true
	check(not old.view.static_background, "the background can resume too")
	particles.button_pressed = false
	background.button_pressed = false
	var saved := Entry.PlayerSettings.new()
	check(not saved.moving_particles and not saved.moving_background and saved.moving_effects,
			"both switches save without changing effects")
	entry._toggle_panel()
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
	var replacement := (entry._attempt.host as RecoveryHost).receiver()
	check(replacement.live_client().request_background and replacement.static_particles
			and replacement.static_background and not replacement.static_shaders,
			"the replacement receiver starts with the saved motion choices")
	check(replacement.backing_scale == 0.5 and entry._attempt.view.backing_scale == 0.5,
		"the replacement receiver starts with the saved resolution")
	replacement.free()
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


func check_shape() -> void:
	prepare()
	entry.display.mobile = true
	root.size = Vector2i(2400, 1080)
	(entry.display as Screen).keyboard = true
	root.size = Vector2i(2400, 700)
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "landscape join")
	check(is_equal_approx(joins[0].get("aspect", 0.0), 2400.0 / 1080), "join reports landscape box")
	(entry.display as Screen).keyboard = false
	root.size = Vector2i(1080, 2400)
	await advance(500)
	check(aspects.is_empty() and entry._attempt != null, "a settled rotation waits for the stream")
	await stream("a", false)
	await advance(0)
	check(aspects.size() == 1 and is_equal_approx(aspects[0].aspect, 1080.0 / 2400),
		"portrait box sent after stream before first picture")
	submit()
	entry._toggle_panel()
	(entry.display as Screen).keyboard = true
	root.size = Vector2i(1080, 1500)
	await advance(500)
	(entry.display as Screen).keyboard = false
	root.size = Vector2i(1080, 2400)
	entry._toggle_panel()
	await advance(500)
	check(aspects.size() == 1, "settings and keyboard leave the box alone")
	(entry.display as Screen).keyboard = true
	root.size = Vector2i(2400, 1080)
	await advance(500)
	(entry.display as Screen).keyboard = false
	await advance(0)
	await advance(399)
	check(aspects.size() == 1, "wait from keyboard dismissal even without another resize")
	await advance(1)
	check(aspects.size() == 2 and is_equal_approx(aspects[1].aspect, 2400.0 / 1080),
		"send rotation 400 ms after keyboard dismissal")
	await advance(500)
	check(aspects.size() == 2, "send the uncovered box once")

	prepare()
	root.size = Vector2i(1024, 768)
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "desktop join")
	check(is_equal_approx(joins[0].get("aspect", 0.0), 1920.0 / 1080), "join anticipates full screen")
	await stream()
	submit()
	root.size = Vector2i(1920, 1080)
	await advance(500)
	check(aspects.is_empty(), "automatic full screen needs no correction")
	root.size = Vector2i(1024, 768)
	await advance(399)
	root.size = Vector2i(1280, 800)
	await advance(399)
	check(aspects.is_empty(), "wait from the last window change")
	await advance(1)
	check(aspects.size() == 1 and is_equal_approx(aspects[-1].aspect, 1.6), "settled desktop window")
	root.size = Vector2i(1440, 900)
	await advance(400)
	root.size = Vector2i(1600, 300)
	await advance(400)
	root.size = Vector2i(250, 1100)
	await advance(400)
	check(aspects.size() == 1, "skip same ratio and out-of-range shapes")
	root.size = Vector2i(300, 1200)
	await advance(400)
	root.size = Vector2i(2000, 400)
	await advance(400)
	check(aspects.size() == 3 and aspects[1].aspect == 0.25 and aspects[2].aspect == 5,
		"send both inclusive limits")

	prepare()
	entry.display.mobile = true
	root.size = Vector2i(2000, 300)
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "join outside the limits")
	check(not joins[0].has("aspect"), "omit out-of-range join")
	root.size = Vector2i(800, 600)
	await advance(399)
	await stream()
	check(aspects.is_empty(), "stream waits for the box to settle")
	await advance(1)
	check(aspects.size() == 1 and is_equal_approx(aspects[0].aspect, 4.0 / 3), "first valid box after join")

	prepare()
	offer.erase("aspect")
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "join without negotiation")
	await stream()
	submit()
	root.size = Vector2i(1280, 720)
	await advance(500)
	check(not joins[0].has("aspect") and aspects.is_empty(), "no shape without negotiation")


func check_keyboard_rotation() -> void:
	prepare()
	var screen := entry.display as Screen
	screen.mobile = true
	root.size = Vector2i(1080, 2400)
	screen.keyboard = true
	root.size = Vector2i(2400, 1080)
	screen.keyboard = false
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "join after keyboard closes")
	check(is_equal_approx(joins[0].get("aspect", 0.0), 2400.0 / 1080), "join sees rotation under keyboard")


func check_landscape() -> void:
	prepare()
	var screen := entry.display as Screen
	screen.mobile = true
	root.size = Vector2i(1080, 2400)
	check(not screen.landscape, "the screen turns freely before the join")
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "join from an upright phone")
	check(screen.landscape and is_equal_approx(joins[0].get("aspect", 0.0), 2400.0 / 1080),
		"join turns the phone and reports the turned box")
	await stream()
	submit()
	await advance(500)
	check(aspects.size() == 1 and is_equal_approx(aspects[0].aspect, 1080.0 / 2400),
		"a window that did not turn is reported with the first picture")
	await lose()
	check(screen.landscape, "a reconnect stays in landscape")
	entry._leave()
	check(not screen.landscape, "the screen turns freely after leaving")


func check_left_over_keyboard() -> void:
	prepare()
	var screen := entry.display as Screen
	screen.mobile = true
	root.size = Vector2i(1080, 2400)
	screen.field = false
	screen.keyboard = true
	root.size = Vector2i(2400, 1080)
	await entry._fetch(entry._host)
	await until_true(func() -> bool: return joins.size() == 1, "join with a left-over keyboard")
	check(is_equal_approx(joins[0].get("aspect", 0.0), 2400.0 / 1080), "a keyboard nobody opened hides no shape")
	screen.field = true
	root.size = Vector2i(2400, 600)
	screen.field = false
	await advance(500)
	check(aspects.is_empty(), "an opened keyboard leaves the box alone until it closes")


func close_stream(attempt: Entry.Attempt, code: int, reason: String) -> void:
	var client := attempt.view.live_client() as Transport.Client
	client.peer_code = code
	client.peer_reason = reason
	attempt.view._quit(1)


func check_stream_loss(code: int, reason: String) -> void:
	await play()
	close_stream(entry._attempt, code, reason)
	await until_true(func() -> bool: return entry._attempt == null, "stream closed")
	await advance(499)
	check(joins.size() == 1 and not entry._way.visible, "ordinary stream loss waits")
	await advance(1)
	await until_true(func() -> bool: return joins.size() == 2, "rejoin after ordinary stream loss")
	check(entry._way.visible, "ordinary stream loss dims after 500 ms")


## The host had accepted the player, so a loss before the first picture tries again by itself.
func check_early_loss(by_stream: bool) -> void:
	prepare()
	await entry._fetch(entry._host)
	await expect_join("Alex")
	await stream("early")
	if by_stream:
		close_stream(entry._attempt, 1008, "send queue limit")
		await until_true(func() -> bool: return entry._attempt == null, "stream closed before a picture")
	else:
		await lose()
	await advance(1)
	check(entry._way.visible and not entry._hosts.visible and joins.size() == 1,
		"a loss before the first picture says at once that it returns")
	await advance(499)
	await until_true(func() -> bool: return joins.size() == 2, "rejoin after an early loss")
	check(joins[1].get("playerId") == "early", "the early return asks for the same player")
	await stream("early")
	submit()
	check(entry._playing and not entry._way.active, "the second attempt plays")
	await lose()
	entry._leave()


## Leaving the app for a moment is not a loss, however often it happens on the way back.
func check_early_pauses() -> void:
	prepare()
	await entry._fetch(entry._host)
	await expect_join("Alex")
	await stream("early")
	await lose()
	for i: int in 7:
		await advance(2000)
		await until_true(func() -> bool: return joins.size() == i + 2, "join %d after a pause" % (i + 2))
		await stream("early")
		entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
		await process_frame
		entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	await advance(2000)
	await until_true(func() -> bool: return joins.size() == 9, "join after the last pause")
	check(entry._way.active and not entry._hosts.visible, "pauses do not end the way back")
	entry._leave()


## A host that answers but whose stream never shows a picture is not asked for ever.
func check_early_limit(late: bool) -> void:
	prepare()
	await entry._fetch(entry._host)
	await expect_join("Alex")
	for i: int in (2 if late else 6):
		await stream("early")
		if late and i == 1:
			entry._attempt._deadline = 0
			await advance(1)
		else:
			close_stream(entry._attempt, 1008, "send queue limit")
			await until_true(func() -> bool: return entry._attempt == null, "early loss %d" % i)
		if entry._hosts.visible:
			break
		await advance(2000)
		await until_true(func() -> bool: return joins.size() == i + 2, "join %d" % (i + 2))
	check(entry._hosts.visible and not entry._way.active, "early losses end the join")
	check(joins.size() == (2 if late else 6), "after %d joins" % joins.size())
	await advance(3000)
	check(entry._hosts.visible and joins.size() == (2 if late else 6), "and stay ended")


## A host that takes nobody in is not asked again by itself.
func check_refused_control() -> void:
	prepare()
	await entry._fetch(entry._host)
	await expect_join("Alex")
	await lose()
	await advance(3000)
	check(entry._hosts.visible and joins.size() == 1, "a loss before the host's answer returns to hosts")


func change_presentation(attempt: Entry.Attempt, by_close := false) -> void:
	if by_close:
		close_stream(attempt, 4000, "presentation")
		return
	# What the adapter returned after accepting the next stream declaration.
	attempt.view._begin_session({"errors": PackedStringArray(), "kind": "session",
		"record": {"meta": {"session_id": "fixture", "viewport": {"presentation_size": [1600, 720]}}}})


func check_ending(size_first: bool, by_close := false) -> void:
	root.size = Vector2i(1280, 720)
	await play()
	var old := entry._attempt
	var reasons: Array[String] = []
	old.closed.connect(func(reason: String, _text: String) -> void: reasons.append(reason))
	root.size = Vector2i(1200, 900)
	await advance(200)
	if size_first:
		change_presentation(old, by_close)
	else:
		send({"type": "ending", "reason": "presentation"})
	await until_true(func() -> bool: return joins.size() == 2, "immediate presentation attempt")
	if joins.size() != 2:
		return
	if size_first:
		old.event({"type": "receive", "text": JSON.stringify({"type": "ending",
			"viewGeneration": old.generation, "reason": "presentation"})})
	else:
		change_presentation(old, by_close)
	await advance(0)
	check(reasons == ["presentation"] and joins[1].get("playerId") == "a", "one presentation close")
	check(entry._way.retained == old and not old.allowed and not entry._playing
		and old._viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED, "freeze the old picture")
	check(is_equal_approx(joins[1].get("aspect", 0.0), 1200.0 / 900), "rejoin measures the current window")
	await advance(3999)
	check(not entry._way.visible and not entry._connecting.visible, "presentation stays undimmed")
	await advance(1)
	check(entry._way.visible and entry._way.get_node("%Message").text == "Reconnecting…", "four second delay")
	check(aspects.is_empty(), "no pending resize survives recovery")
	if size_first:
		await stream("b")
		var second := entry._attempt
		change_presentation(second, by_close)
		await until_true(func() -> bool: return joins.size() == 3, "size changed before a replacement drew")
		check(not is_instance_valid(second) and entry._way.retained == old and joins[-1].get("playerId") == "b",
			"keep the last drawn picture and retry the latest player")
		await stream("c", true, 1600)
		key(KEY_P)
		await advance(1)
		check(inputs.is_empty() and entry._way.retained == old, "no input until the replacement draws")
		submit()
		await advance(1)
		check(not is_instance_valid(old) and entry._playing, "replace on submission")
		return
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
		await selection("", 3)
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
	check(notice.text == "The host is not sharing this screen. Turn sharing on in the game on the host, or join as a player." and entry._way.retained != null, "host message over last picture")
	var field := await edit_settings_name("Sa")
	offer.refusal.text = "Still waiting"
	await advance(1999)
	check(paths.count(OFFER) == 2, "no early access request")
	await advance(1)
	await until_true(func() -> bool: return paths.count(OFFER) == 3 and entry._way._request_at >= 0, "second access refusal")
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


func stick(button: JoyButton, pressed: bool, device := 0) -> void:
	var event := InputEventJoypadButton.new()
	event.device = device
	event.button_index = button
	event.pressed = pressed
	root.push_input(event)


func check_pad_actions(names: Array[String]) -> void:
	# The final Start release follows every earlier action on the control socket.
	pad(JOY_BUTTON_START)
	await until_true(func() -> bool:
		return not inputs.is_empty() and inputs.back().action.input == "start" and not inputs.back().action.pressed,
		"last gamepad release")
	var expected: Array[Dictionary] = []
	for id: String in names + ["start"]:
		for pressed: bool in [true, false]:
			expected.append({"kind": "pad", "input": id, "pressed": pressed})
	var actions := inputs.map(func(message: Dictionary) -> Dictionary: return message.action)
	check(actions == expected, "gamepad presses and releases in order for %s" % [names])


func check_pad() -> void:
	await play()
	for button: JoyButton in [JOY_BUTTON_A, JOY_BUTTON_B, JOY_BUTTON_X, JOY_BUTTON_Y, JOY_BUTTON_DPAD_UP,
			JOY_BUTTON_DPAD_DOWN, JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_LEFT_SHOULDER,
			JOY_BUTTON_RIGHT_SHOULDER, JOY_BUTTON_BACK, JOY_BUTTON_LEFT_STICK, JOY_BUTTON_RIGHT_STICK]:
		pad(button)
	var motion := InputEventJoypadMotion.new()
	for axis: JoyAxis in [JOY_AXIS_TRIGGER_LEFT, JOY_AXIS_TRIGGER_RIGHT, JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y,
			JOY_AXIS_RIGHT_X, JOY_AXIS_RIGHT_Y]:
		motion.axis = axis
		for value: float in [0.54, 0.55, 0.4, -1.0, -0.36, -0.35]:
			motion.axis_value = value
			root.push_input(motion)
	await check_pad_actions(["faceSouth", "faceEast", "faceWest", "faceNorth", "dpadUp", "dpadDown",
		"dpadLeft", "dpadRight", "leftBumper", "rightBumper", "select", "stickPress", "rightStickPress",
		"leftTrigger", "rightTrigger", "stickRight", "stickLeft", "stickDown", "stickUp",
		"rightStickRight", "rightStickLeft", "rightStickDown", "rightStickUp"])


func check_pad_removal() -> void:
	await play()
	var held_key := InputEventKey.new()
	held_key.keycode = KEY_P
	held_key.pressed = true
	root.push_input(held_key)
	stick(JOY_BUTTON_RIGHT_STICK, true)
	var motion := InputEventJoypadMotion.new()
	motion.axis = JOY_AXIS_RIGHT_X
	motion.axis_value = 1.0
	root.push_input(motion)
	var pending := entry._attempt._pending
	Input.joy_connection_changed.emit(1, false)
	check(entry._attempt._pending == pending and
		entry._attempt.controls.held.keys() == ["KeyP", "rightStickPress", "rightStickRight"],
		"removing an idle pad sends nothing and leaves the other pad held")
	Input.joy_connection_changed.emit(0, false)
	check(entry._attempt.controls.held.keys() == ["KeyP"], "removing the pad releases only pad controls")
	pad(JOY_BUTTON_RIGHT_STICK)
	held_key.pressed = false
	root.push_input(held_key)
	await until_true(func() -> bool:
		return not inputs.is_empty() and inputs.back().action.kind == "key" and not inputs.back().action.pressed,
		"key released after pad replacement")
	var actions := inputs.map(func(message: Dictionary) -> Dictionary: return message.action)
	check(actions == [
		{"kind": "key", "key": "KeyP", "pressed": true},
		{"kind": "pad", "input": "rightStickPress", "pressed": true},
		{"kind": "pad", "input": "rightStickRight", "pressed": true},
		{"kind": "pad", "input": "rightStickPress", "pressed": false},
		{"kind": "pad", "input": "rightStickRight", "pressed": false},
		{"kind": "pad", "input": "rightStickPress", "pressed": true},
		{"kind": "pad", "input": "rightStickPress", "pressed": false},
		{"kind": "key", "key": "KeyP", "pressed": false},
	], "balance each held pad action once and forward a fresh press")

	await play()
	motion.device = 1
	motion.axis = JOY_AXIS_TRIGGER_LEFT
	root.push_input(motion)
	motion.device = 0
	root.push_input(motion)
	Input.joy_connection_changed.emit(0, false)
	check(entry._attempt.controls.held.has("leftTrigger"), "a duplicate trigger press cannot change its owner")
	Input.joy_connection_changed.emit(1, false)
	check(entry._attempt.controls.held.is_empty(), "the original pad releases the trigger on removal")
	await check_pad_actions(["leftTrigger"])


func check_refused_press() -> void:
	await play(true)
	var attempt := entry._attempt
	stick(JOY_BUTTON_RIGHT_STICK, true)
	await until_true(func() -> bool: return inputs.size() == 1, "R3 alone reaches the host immediately")
	if inputs.is_empty():
		return
	check(inputs[0].action.input == "rightStickPress" and inputs[0].action.pressed, "right stick press")
	send({"type": "result", "requestId": inputs[0].requestId, "hostFrame": 1, "outcome": "refused"})
	await until_true(func() -> bool: return attempt._pending == 0, "refused R3 answered")
	check(entry._playing and entry._attempt == attempt and attempt.player_id == "a"
		and attempt.allowed and not entry._panel.visible,
		"refused R3 keeps the same player in the game")
	stick(JOY_BUTTON_RIGHT_STICK, false)
	pad(JOY_BUTTON_A)
	await check_pad_actions(["rightStickPress", "faceSouth"])


func check_chord() -> void:
	for first: JoyButton in [JOY_BUTTON_LEFT_STICK, JOY_BUTTON_RIGHT_STICK]:
		var left := first == JOY_BUTTON_LEFT_STICK
		var second := JOY_BUTTON_RIGHT_STICK if left else JOY_BUTTON_LEFT_STICK
		var id := "stickPress" if left else "rightStickPress"
		await play()
		stick(first, true)
		check(entry._attempt.controls.held.has(id) and not entry._panel.visible, id + " goes straight to the game")
		stick(second, true)
		check(entry._panel.visible and entry._attempt.controls.held.is_empty(), id + " released on opening Settings")
		stick(second, true)
		check(entry._panel.visible, "holding both sticks cannot close Settings")
		stick(first, false)
		stick(second, false)
		stick(second, true)
		stick(first, true)
		check(not entry._panel.visible, "both sticks close Settings")
		stick(first, true)
		stick(second, true)
		check(not entry._panel.visible and entry._attempt.controls.held.is_empty(), "held chord stays out of play")
		stick(first, false)
		stick(second, false)
		pad(first)
		pad(second)
		await check_pad_actions([id, id, "rightStickPress" if left else "stickPress"])
	await play()
	stick(JOY_BUTTON_LEFT_STICK, true)
	stick(JOY_BUTTON_RIGHT_STICK, true, 1)
	check(not entry._panel.visible, "two different gamepads cannot form a chord")
	entry.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	entry.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	pad(JOY_BUTTON_RIGHT_STICK)
	check(not entry._panel.visible, "focus loss forgets held sticks")
	send({"type": "access", "allowed": false})
	await until_true(func() -> bool: return not entry._attempt.allowed, "input access revoked")
	stick(JOY_BUTTON_LEFT_STICK, true)
	Input.joy_connection_changed.emit(0, false)
	pad(JOY_BUTTON_RIGHT_STICK)
	check(not entry._panel.visible, "a replacement gamepad cannot complete an old chord")
	stick(JOY_BUTTON_LEFT_STICK, true)
	stick(JOY_BUTTON_RIGHT_STICK, true)
	check(entry._panel.visible, "Settings still opens without input access")


func check_manual() -> void:
	const NOTICE := "The selected seat is unavailable. Choose a player."
	for code: String in ["place-taken", "name-unknown"]:
		await request_seat()
		offer.autoSeat = false
		offer.refusal = {"code": code, "text": "Host refusal"}
		send({"type": "result", "requestId": inputs[0].requestId, "hostFrame": 1, "outcome": "ok"})
		await until_true(func() -> bool: return entry._selection.visible, "manual seat refused in offer")
		check(entry._selection.player.visible and entry._selection.get_node("%Message").text == NOTICE
			and joins.size() == 1 and entry._selected_seat.is_empty(), "%s offer explains how to choose again" % code)
	for mode: String in ["interrupted", "denied", "place-taken", "name-unknown", "refused", "downgraded", "stream only"]:
		await request_seat()
		if mode == "interrupted":
			await lose()
		else:
			if mode == "stream only":
				offer.layers.resize(1)
			send({"type": "result", "requestId": inputs[0].requestId, "hostFrame": 1,
				"outcome": "refused" if mode == "refused" else "ok"})
		if mode in ["refused", "stream only"]:
			await selection(NOTICE, 1)
			continue
		await until_true(func() -> bool: return joins.size() == 2, "seat join after " + mode)
		check(joins[1].get("seatId") == "02" and not joins[1].has("playerId") and joins[1].name == "Alex",
			"manual seat only after " + mode)
		if mode == "denied":
			send({"type": "denied", "text": "Not available"})
			await selection("Not available", 2)
		elif mode in ["place-taken", "name-unknown"]:
			send({"type": "denied", "code": mode, "text": "Host refusal"})
			await selection(NOTICE, 2)
		elif mode == "downgraded":
			entry._attempt.fallback()
			await selection(NOTICE, 2)
		else:
			await stream("b")
			submit()
			await lose()
			await advance(500)
			await until_true(func() -> bool: return joins.size() == 3, "manual place on later loss")
			check(joins[2].get("seatId") == "02" and not joins[2].has("playerId"), "manual place persists")


## The kept picture ends after the next one has started, so each call names its own.
func check_extension() -> void:
	Transport.install_extension()
	await play()
	var calls: Array = entry._extension.calls
	var first := entry._attempt.image.get_instance_id()
	await lose()
	await advance(500)
	await until_true(func() -> bool: return joins.size() == 2, "a new generation beside an extension")
	await stream()
	var second := entry._attempt.image.get_instance_id()
	check(second != first and calls == [["started", first], ["started", second]],
		"the new picture starts while the old one is kept: %s" % [calls])
	submit()
	await advance(1)
	check(calls.slice(2) == [["ended", first]], "the kept picture ends when replaced: %s" % [calls])
	entry.return_to_hosts("")
	await advance(0)
	check(calls.slice(3) == [["ended", second]], "leaving ends the new one: %s" % [calls])
	entry.free()
	entry = null
	Transport.remove_extension()
	Transport.install_extension("extends RefCounted\n")
	await play()
	check(entry._extension == null, "a script that is not a Node is skipped")
	entry.free()
	entry = null
	Transport.remove_extension()


func run() -> void:
	await check_extension()
	await check_pad()
	await check_pad_removal()
	await check_refused_press()
	await check_chord()
	await check_loss(false)
	await check_loss(true)
	await check_reload()
	await check_shape()
	await check_keyboard_rotation()
	await check_landscape()
	await check_left_over_keyboard()
	await check_ending(false)
	await check_ending(true)
	await check_ending(false, true)
	await check_ending(true, true)
	await check_stream_loss(4001, "presentation")
	await check_stream_loss(4000, "other")
	await check_early_loss(true)
	await check_early_loss(false)
	await check_early_pauses()
	await check_early_limit(false)
	await check_early_limit(true)
	await check_refused_control()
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
