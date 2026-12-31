extends SceneTree
## Sound in a session: when the host is asked for it, what the player reads and how
## every way of ending closes the track. The track is a stand-in. The core, the
## profile, the control socket and the app's screens are the real ones, and the
## adapter library is installed, as in a build.

const Scene = preload("res://shell/session/entry.tscn")
const Entry = preload("res://shell/session/entry.gd")
const Attempt = preload("res://shell/session/attempt.gd")
const Sound = preload("res://shell/session/sound.gd")
const WebTransport = preload("res://shell/session/web_transport.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const Fields = preload("res://shell/session/profile_fields.gd")
## The fixture host, control socket and receiver stand-in of the transport suite.
const Transport = preload("res://session_transport_test.gd")

const HTTPS := "https://192.168.1.5:13337"
const HTTP := "http://192.168.1.5:13337"
const BUNDLE_SETTING := "network/tls/certificate_bundle_override"
const BUNDLE := "user://bundle.crt"
const ROUTE := "00112233445566778899aabbccddeeff"
const HELP := "Play the game's sound on this device."

var credential := "ef".repeat(32)
var passed := 0
var failed := 0
var server := Transport.Server.new()
var entry: Entry
var host: SoundHost
var syncs := 0


class FakeTrack extends "res://shell/render_stream/rs_audio_track.gd":
	static var made: Array = []
	## Opens that came while the player's choice was off or the volume 0.
	static var unwished := 0
	static var refusal := ""
	var opens: Array = []
	var now := CLOSED
	var gain := -1.0
	var on_close := Callable()

	func _init() -> void:
		super()
		made.append(self)

	func open(url: String, hashes: String, connect_timeout_ms: int, prefix: String, credential: String,
			view_token: String) -> String:
		return _take([url, hashes, connect_timeout_ms, prefix, credential, view_token])

	func open_websocket(url: String, resource_base: String, connect_timeout_ms: int, authorities_pem: String,
			credential: String, view_token: String) -> String:
		return _take([url, resource_base, connect_timeout_ms, authorities_pem, credential, view_token])

	func _take(arguments: Array) -> String:
		if not get_parent().wanted or get_parent().volume == 0:
			unwished += 1
		if not refusal.is_empty():
			return refusal
		opens.append(arguments)
		now = PLAYING
		return ""

	func close() -> void:
		if now == CLOSED:
			return
		now = CLOSED
		if on_close.is_valid():
			on_close.call()

	func state() -> int:
		return now

	func set_volume(volume: float) -> void:
		gain = volume


class SoundHost extends Transport.FixtureHost:
	var offers_audio := true

	func _read(kind: String, limit: int, query := "") -> Dictionary:
		var reply := super(kind, limit, query)
		if kind == "offer" and offers_audio:
			var offer: String = reply.bytes.get_string_from_utf8()
			reply.bytes = ('{"audio":true,' + offer.substr(1)).to_utf8_buffer()
		return reply


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func frames(count := 3) -> void:
	for i: int in count:
		await process_frame


func until(condition: Callable, label: String, limit := 5000) -> bool:
	var end := Time.get_ticks_msec() + limit
	while not condition.call():
		if Time.get_ticks_msec() > end:
			check(false, "timed out: " + label)
			return false
		await process_frame
	return true


func saved() -> PlayerSettings:
	return PlayerSettings.new()


## Starts from no settings file, or from one that says `sound`.
func fresh(sound := false) -> void:
	DirAccess.remove_absolute(PlayerSettings.PATH)
	if sound:
		saved().save_sound(true)


func join(layer := "C", offered := true, address := HTTPS) -> void:
	server.reset()
	FakeTrack.made.clear()
	entry = Scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	host = SoundHost.new(address)
	host.port = server.listener.get_local_port()
	host.offers_audio = offered
	entry.add_child(host)
	entry._host = host
	entry._host_name = "Fixture"
	entry._hosts.dismiss()
	entry._connecting.present("Fixture")
	await choose(layer)


func choose(layer: String) -> void:
	entry._hosts.settings.session_name = "Alex"
	entry._hosts.settings.auto_join = true
	entry._hosts.settings.extra_controls = layer != "C"
	entry._hosts.settings.local_prediction = layer == "A"
	await entry._fetch(host)
	var joins := server.sent("join").size()
	await until(func() -> bool: return server.sent("join").size() > joins, "join")
	server.send({"type": "seat", "seatId": "01"})


## Sends the stream and settles its connection: "wt" opens over WebTransport,
## "relay" has no endpoint and "missed" is not answered, and both then open over the
## relay. "opening", "relay opening" and "missed opening" leave the opening to the caller.
func stream(way := "wt", audio := true) -> void:
	var base := "/render-stream/" + ROUTE
	var value := {"url": base + "/ws", "resourceBase": base, "token": "cd".repeat(32), "protocol": 24,
		"presentation": [1280, 720]}
	if not way.begins_with("relay"):
		value.webTransport = {"port": 13337, "certificateHashes": ["ab".repeat(32), "01".repeat(32)]}
	if audio:
		value.audio = {"token": credential}
	server.send({"type": "stream", "descriptor": value, "presentationRevision": 5})
	await until(func() -> bool: return not host.views.is_empty(), "a receiver")
	await frames()
	if way.begins_with("missed"):
		host.views[0].give_up("no_answer")
		await until(func() -> bool: return host.views.size() == 2, "the relay's receiver")
	if way in ["wt", "relay", "missed"]:
		host.views.back().stub().answer("open")
	await frames()


func leave() -> void:
	entry.return_to_hosts("")
	await frames()
	entry.free()
	server.reset()
	WebTransport._failed.clear()


func sound() -> Sound:
	return entry._attempt.sound


## The newest track, or null before the first.
func track() -> FakeTrack:
	return FakeTrack.made.back() if not FakeTrack.made.is_empty() else null


func playing() -> bool:
	return track() != null and track().now != track().CLOSED


## The `on` of every record the host has received.
func records() -> Array:
	return server.sent("audio").map(func(record: Dictionary) -> bool: return record.on)


## Waits for the host to have `expected`, and no more shortly after.
func sent(expected: Array, label: String) -> void:
	await until(func() -> bool: return records().size() >= expected.size(), label, 3000)
	await frames(6)
	check(records() == expected, "%s: records %s, expected %s" % [label, records(), expected])


## Returns when the client has read everything sent to it so far.
func sync() -> void:
	syncs += 1
	var mark := "sync %d" % syncs
	var heard: Array[bool] = [false]
	var listen := func(text: String, _stage: String) -> void:
		if text == mark:
			heard[0] = true
	var attempt := entry._attempt
	attempt.progress.connect(listen)
	server.send({"type": "progress", "text": mark})
	await until(func() -> bool: return heard[0], mark)
	if is_instance_valid(attempt):
		attempt.progress.disconnect(listen)
	await frames(2)


func answer(state: String) -> void:
	server.send({"type": "audio", "state": state})
	await sync()


func open_panel() -> Fields:
	entry._panel.open(entry._attempt)
	await frames()
	return entry._panel.get_node("%ProfileFields") as Fields


func row(name: String) -> Fields.Row:
	return entry._panel.get_node("%ProfileFields").get_node_or_null(name)


func switch() -> Button:
	return row("Sound").control


func slider() -> HSlider:
	return row("SoundVolume")._slider


## Whether the volume's number and filled track are drawn in the theme's colour of the name.
func volume_drawn_in(colour: String) -> bool:
	var wanted := row("SoundVolume").get_theme_color(colour, "Couch")
	var number: Label = row("SoundVolume")._value_label
	var filled := slider().get_theme_stylebox("grabber_area") as StyleBoxFlat
	var number_colour := "muted" if colour == "muted" else "text"
	return filled.bg_color == wanted \
			and number.get_theme_color("font_color") == row("SoundVolume").get_theme_color(number_colour, "Couch")


func line() -> String:
	var label := entry._panel.get_node("%Transport") as Label
	return label.text if label.visible else ""


func help_strip() -> String:
	return (entry._panel.get_node("%HelpText") as RichTextLabel).get_parsed_text()


## Sound is off until the player says so: nothing is asked and nothing is made.
func off_at_first() -> void:
	for layer: String in ["C", "B", "A"]:
		fresh()
		var at := "off, layer " + layer
		await join(layer)
		check("audio" in host.installed and server.sent("join")[0].get("audio") == true
				and server.sent("join")[0].layer == layer, "%s: asks for sound: %s" % [at, server.messages])
		await stream()
		await frames(10)
		check(records().is_empty() and FakeTrack.made.is_empty() and sound().get_child_count() == 0,
				"%s: no record and no track: %s" % [at, records()])
		var fields := await open_panel()
		check(row("Sound") != null and row("Sound").title.text == "Sound" and row("Sound").affects == "device"
				and row("Sound").group == "sound" and row("SoundVolume").group == "sound",
				"%s: the switch is this device's, on the sound page" % at)
		check(not switch().button_pressed and not switch().disabled and row("Sound").help == HELP,
				"%s: off and usable" % at)
		check(row("SoundVolume").title.text == "Sound volume" and not slider().editable and slider().value == 20
				and slider().focus_mode == Control.FOCUS_NONE and row("SoundVolume").focus_target() == null,
				"%s: the volume is at 100 and not usable while off: %s" % [at, slider().value])
		check(volume_drawn_in("muted"), "%s: its number and filled track are muted" % at)
		check(fields.page_rows().find(row("SoundVolume")) == fields.page_rows().find(row("Sound")) + 1,
				"%s: the volume is below the switch" % at)
		check(line().is_empty(), "%s: no line: %s" % [at, line()])
		entry._panel.close()
		await leave()


func kept_sound_rows() -> void:
	fresh()
	await join()
	await stream()
	entry._panel.open(entry._attempt, entry._hosts.settings)
	var toggle := switch()
	var volume_control := slider()
	entry._panel.close()
	entry._set_sound_volume(45)
	entry._set_sound(true)
	await sent([true], "sound enabled with settings closed")
	await answer("on")
	entry._panel.open(entry._attempt, entry._hosts.settings)
	check(switch() == toggle and slider() == volume_control and quietly_on(45),
			"kept sound rows show the new switch and volume")
	entry._panel.close()
	await leave()


## On asks the host, plays on its answer, closes before off is sent and is remembered.
func on_and_remembered() -> void:
	fresh()
	await join()
	await stream()
	await open_panel()
	switch().button_pressed = true
	await sent([true], "switched on")
	check(FakeTrack.made.is_empty(), "no track before the host answers")
	check(saved().sound and switch().button_pressed and slider().editable and line().is_empty(),
			"on is saved, shown, and the volume usable")
	check(volume_drawn_in("accent"), "and drawn as usable")
	await answer("on")
	check(FakeTrack.made.size() == 1 and playing(), "one track on the answer")
	var prefix := WebTransport.prefix_of(ROUTE)
	var wanted := ["https://192.168.1.5:13337/render-stream?protocol=render-stream-audio.1",
		"ab".repeat(32) + "," + "01".repeat(32), Sound.CONNECT_MS, prefix, credential, "cd".repeat(32)]
	check(track().opens == [wanted] and track().gain == 1.0, "opened with the stream's: %s" % [track().opens])
	for view: Transport.FakeView in host.views:
		check(not view.stub().descriptors[0].has("audio"), "the receiver is not given the credential")
	var order := []
	track().on_close = func() -> void: order.append("close")
	sound().asked.connect(func(on: bool) -> void: order.append("ask %s" % on))
	switch().button_pressed = false
	check(order == ["close", "ask false"], "off closes the track, then sends: %s" % [order])
	await sent([true, false], "switched off")
	await answer("off")
	check(not playing() and not saved().sound, "off and saved")
	switch().button_pressed = true
	await sent([true, false, true], "switched on again")
	await answer("on")
	check(FakeTrack.made.size() == 1 and track().opens.size() == 2 and playing(), "the same track opens again")
	entry._panel.close()
	check(playing(), "closing the panel leaves it playing")
	await leave()
	# A new start of the app reads the choice and asks by itself.
	await join()
	await stream()
	await sent([true], "remembered")
	await answer("on")
	check(playing(), "and plays")
	await open_panel()
	check(switch().button_pressed, "shown on")
	entry._panel.close()
	await leave()


## Each reason, only while the choice is on: in the line above the list and as the
## switch's help.
func reasons() -> void:
	var missed := "UDP port 13337 did not answer. Using the host's HTTPS connection."
	for variant: Array in [
			["not offered", false, "wt", false, "", Sound.NOT_OFFERED],
			["the host's own screen", true, "wt", false, "", Sound.OWN_SCREEN],
			["an older adapter, no endpoint", true, "relay", true, "", Sound.NOT_HERE],
			["an older adapter, a missed connection", true, "missed", true, "", Sound.NOT_HERE],
			["unavailable", true, "wt", true, "unavailable", Sound.UNAVAILABLE],
			["the track gave up", true, "wt", true, "gave up", Sound.LOST],
			["the track was refused", true, "wt", true, "refused", Sound.LOST]]:
		var at: String = variant[0]
		var offered: bool = variant[1]
		var way: String = variant[2]
		var why: String = variant[5]
		var note := missed if way == "missed" else ""
		if why == Sound.NOT_HERE:
			# A class without the track's WebSocket method.
			Sound.adapter_class = &"RefCounted"
		fresh()
		await join("C", offered)
		check(server.sent("join")[0].has("audio") == offered, "%s: the join" % at)
		await stream(way, variant[3])
		await open_panel()
		check(line() == note and row("Sound").help == HELP, "%s: nothing shown while off: %s" % [at, line()])
		FakeTrack.refusal = "no adapter" if variant[4] == "refused" else ""
		switch().button_pressed = true
		var asks: bool = not (variant[4] as String).is_empty()
		if asks:
			await sent([true], at)
			await answer("unavailable" if variant[4] == "unavailable" else "on")
			if variant[4] == "gave up":
				track().now = track().GIVEN_UP
			if variant[4] != "unavailable":
				await sent([true, false], at + " tells the host to stop")
				await answer("off")
		await frames()
		var expected := why if note.is_empty() else note + "\n" + why
		check(line() == expected, "%s line: %s" % [at, line()])
		check(row("Sound").help == why, "%s help: %s" % [at, row("Sound").help])
		switch().grab_focus()
		await frames()
		check(help_strip().contains(why) and not help_strip().contains("Takes effect"),
				"%s help strip: %s" % [at, help_strip()])
		check(switch().button_pressed and not switch().disabled and slider().editable and saved().sound,
				"%s: the switch shows the choice and stays usable" % at)
		check(not playing() and entry._attempt != null, "%s: no track, and the session goes on" % at)
		await frames(10)
		check(records() == ([true] if variant[4] == "unavailable" else [true, false] if asks else []),
				"%s: nothing more is sent: %s" % [at, records()])
		switch().button_pressed = false
		check(line() == note and row("Sound").help == HELP and help_strip().contains(HELP),
				"%s: nothing shown once off: %s" % [at, line()])
		if not asks:
			# No record for a track that cannot connect, or with none to ask for, however often.
			for on: bool in [true, false, true]:
				switch().button_pressed = on
				await frames(4)
			check(records().is_empty() and FakeTrack.made.is_empty(), "%s: never asked: %s" % [at, records()])
			check(saved().sound, "%s: the choice is kept" % at)
		FakeTrack.refusal = ""
		entry._panel.close()
		await leave()
		Sound.adapter_class = &"RsAudioTrack"


## Over the relay, from the start or after a missed connection, the host is asked once
## the relay's connection has opened, and the track opens over its WebSocket.
func relayed() -> void:
	var base := "/render-stream/" + ROUTE
	var https_base := HTTPS + base
	var wss := https_base.replace("https://", "wss://") + "/ws"
	var file := FileAccess.open(BUNDLE, FileAccess.WRITE)
	file.store_string("a bundle's text")
	file.close()
	for variant: Array in [
			["ws, no endpoint", "relay", HTTP, "", (HTTP + base).replace("http://", "ws://") + "/ws", HTTP + base, ""],
			["wss, the system's authorities", "relay", HTTPS, "", wss, https_base, OS.get_system_ca_certificates()],
			["wss, the configured bundle", "missed", HTTPS, BUNDLE, wss, https_base, "a bundle's text"]]:
		var at: String = variant[0]
		var way: String = variant[1]
		ProjectSettings.set_setting(BUNDLE_SETTING, variant[3])
		fresh()
		await join("C", true, variant[2])
		await stream(way + " opening")
		await open_panel()
		switch().button_pressed = true
		switch().button_pressed = false
		switch().button_pressed = true
		await frames(10)
		check(records().is_empty() and FakeTrack.made.is_empty(),
				"%s: nothing asked before the connection opens: %s" % [at, records()])
		host.views.back().stub().answer("open")
		await sent([true], at + ": asked once it opens")
		await answer("on")
		var wanted := [variant[4], variant[5], Sound.CONNECT_MS, variant[6], credential, "cd".repeat(32)]
		check(playing() and track().opens == [wanted],
				"%s: opened over the WebSocket: %s" % [at, track().opens if track() != null else []])
		var note: String = entry._attempt.transport.note
		check(line() == note and note.is_empty() == (way == "relay") and row("Sound").help == HELP,
				"%s: no reason: %s" % [at, line()])
		check(not host.views.back().stub().descriptors[0].has("audio"),
				"%s: the receiver is not given the credential" % at)
		switch().button_pressed = false
		await sent([true, false], at + ": switched off")
		check(not playing(), "%s: closed" % at)
		entry._panel.close()
		await leave()
	ProjectSettings.set_setting(BUNDLE_SETTING, "")
	DirAccess.remove_absolute(BUNDLE)


## Changes while a record is unanswered wait, and only the newest one is sent.
func quick_changes(way: String) -> void:
	fresh()
	await join()
	await stream(way)
	var wish := func(on: bool) -> void: entry._set_sound(on)
	wish.call(true)
	await sent([true], "on")
	for on: bool in [false, true, false]:
		wish.call(on)
	await sent([true], "changes wait for the answer")
	await answer("on")
	await sent([true, false], "the newest wish is off")
	check(FakeTrack.made.is_empty(), "no track was opened for it")
	for on: bool in [true, false, true]:
		wish.call(on)
	await sent([true, false], "on waits for off's answer")
	await answer("off")
	await sent([true, false, true], "the newest wish is on")
	await answer("on")
	check(playing() and saved().sound, "ends on and playing")
	wish.call(false)
	wish.call(true)
	wish.call(false)
	check(not playing(), "no track while the wish is off")
	await sent([true, false, true, false], "one record for the three changes")
	await answer("off")
	await sent([true, false, true, false], "nothing more once the host is off")
	check(not playing() and not saved().sound and FakeTrack.unwished == 0, "ends off")
	# Off and on again before the host said it cannot: that try is asked once more.
	wish.call(true)
	wish.call(false)
	wish.call(true)
	await answer("unavailable")
	await sent([true, false, true, false, true, true], "the newest wish is asked after the answer")
	await answer("unavailable")
	await sent([true, false, true, false, true, true], "and not again")
	await leave()


func unavailable_unasked() -> void:
	fresh(true)
	await join()
	await stream()
	await sent([true], "on")
	await answer("on")
	await open_panel()
	await answer("unavailable")
	check(not playing() and line() == Sound.UNAVAILABLE, "unasked: closed and said: %s" % line())
	await sent([true], "nothing is sent by itself")
	switch().button_pressed = false
	await sent([true], "the host is not sending, so off needs no record")
	check(line().is_empty(), "nothing shown while off")
	switch().button_pressed = true
	await sent([true, true], "off and on tries again")
	check(line().is_empty(), "the old reason is gone while it tries")
	await answer("on")
	check(playing() and line().is_empty(), "and plays")
	# Unasked while `off` is unanswered: it is not the answer to it.
	switch().button_pressed = false
	await sent([true, true, false], "off")
	await answer("unavailable")
	switch().button_pressed = true
	await sent([true, true, false], "off is still unanswered")
	check(not playing(), "and nothing plays")
	await answer("off")
	await sent([true, true, false, true], "then on is asked")
	await answer("on")
	check(playing() and line().is_empty(), "plays with no reason: %s" % line())
	entry._panel.close()
	await leave()


## Unasked before anything was asked: the remembered choice is not asked over it.
func unavailable_before_asking() -> void:
	fresh(true)
	await join()
	await stream("opening")
	await answer("unavailable")
	host.views[0].stub().answer("open")
	await frames()
	await open_panel()
	await sent([], "nothing is asked of a host that said it cannot")
	check(line() == Sound.UNAVAILABLE and not playing(), "before asking: said after the opening: %s" % line())
	switch().button_pressed = false
	switch().button_pressed = true
	await sent([true], "off and on asks once")
	await answer("on")
	check(playing() and line().is_empty(), "and then plays: %s" % line())
	entry._panel.close()
	await leave()


func gave_up(way: String) -> void:
	fresh(true)
	await join()
	await stream(way)
	await answer("on")
	await open_panel()
	track().now = track().GIVEN_UP
	await sent([true, false], "the host is told to stop, once")
	check(not playing() and saved().sound and switch().button_pressed and line() == Sound.LOST,
			"the choice stays on: %s" % line())
	await answer("off")
	await frames(20)
	check(records() == [true, false] and track().opens.size() == 1, "nothing is tried again by itself")
	switch().button_pressed = false
	switch().button_pressed = true
	await sent([true, false, true], "off and on tries again")
	await answer("on")
	check(playing() and line().is_empty(), "and plays")
	entry._panel.close()
	await leave()


## Every way of ending closes the track while control is open and before the host
## hears of it.
func endings() -> void:
	for way: String in ["leave", "pause", "seat", "bad record", "gone", "control lost"]:
		fresh(true)
		await join("B")
		server.send({"type": "access", "allowed": true})
		await stream()
		await answer("on")
		check(playing(), "%s: playing" % way)
		var attempt := entry._attempt
		var order := []
		var playing_track := track()
		playing_track.on_close = func() -> void:
			server.poll()
			order.append([attempt._peer.get_ready_state() == WebSocketPeer.STATE_OPEN, server.sent("leave").is_empty()])
		var id := attempt.get_instance_id()
		match way:
			"leave": entry._leave()
			"pause": entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
			"seat":
				attempt.event({"type": "submitted", "displayedRevision": 5})
				attempt.event({"type": "input", "displayedRevision": 5,
					"action": {"kind": "seat", "id": "02", "revision": 1}})
				await until(func() -> bool: return server.sent("input").size() == 1, "the seat is asked for")
				server.send({"type": "result", "requestId": int(server.sent("input")[0].requestId),
					"outcome": "ok", "hostFrame": 1})
			"bad record": server.send({"type": "audio", "state": "loud"})
			"gone": entry.return_to_hosts("")
			"control lost": server.peer.close()
		await until(func() -> bool: return not order.is_empty(), way + " closes the track")
		await until(func() -> bool: return entry._attempt == null or entry._attempt.get_instance_id() != id,
				way + " ends the attempt")
		if way != "control lost":
			check(order == [[true, true]], "%s: the track closes before control and the host hears: %s" % [way, order])
		check(playing_track == null or not is_instance_valid(playing_track)
				or playing_track.now == playing_track.CLOSED, "%s: closed" % way)
		if way == "pause":
			server.messages = []
			FakeTrack.made.clear()
			host.views.clear()
			entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
			await until(func() -> bool: return server.sent("join").size() == 1, "resume joins")
			check(server.sent("join")[0].get("audio") == true, "resume asks for sound again")
			server.send({"type": "seat", "seatId": "01"})
			await stream()
			await sent([true], "resume turns it on again")
		if way == "seat":
			# The reconnect runs on a timer, which must fire before the screen is freed.
			await create_timer(0.6).timeout
		await leave()


## What leaves the track alone: access, the panel and a downgrade.
func kept() -> void:
	fresh(true)
	await join("A")
	server.send({"type": "access", "allowed": true})
	await stream()
	await answer("on")
	var closes := [0]
	track().on_close = func() -> void: closes[0] += 1
	for allowed: bool in [false, true, false]:
		server.send({"type": "access", "allowed": allowed})
		await sync()
	await open_panel()
	check(not entry._attempt.allowed and switch() != null and not switch().disabled,
			"without control the switch is usable")
	entry._attempt._disable_prediction()
	entry._attempt.fallback()
	await sync()
	check(entry._attempt.profile == null and playing() and closes[0] == 0, "a downgrade leaves it playing")
	await open_panel()
	check(row("Sound") != null and switch().button_pressed, "the rows stay in live view")
	switch().button_pressed = false
	await sent([true, false], "and off works without control, in live view")
	entry._panel.close()
	await leave()


## The volume reaches the track as it is chosen, and is kept.
func volume() -> void:
	fresh(true)
	await join()
	await stream()
	await answer("on")
	await open_panel()
	check(slider().editable and slider().max_value == 20 and track().gain == 1.0, "usable while on")
	slider().value = 10
	check(row("SoundVolume")._value_label.text == "50", "in steps of 5: %s" % row("SoundVolume")._value_label.text)
	await until(func() -> bool: return track().gain == 0.5, "the volume reaches the track", 2000)
	check(saved().sound_volume == 50 and playing() and records() == [true], "saved, live and no record")
	slider().value = 1
	entry._panel.close()
	check(track().gain == 0.05 and saved().sound_volume == 5, "a number still waiting applies on closing")
	await leave()
	await join()
	await stream()
	await answer("on")
	check(track().gain == 0.05 and sound().volume == 5, "the next session opens at it: %s" % track().gain)
	await leave()


## Whether the panel shows Sound as on and usable at `percent`, with nothing but the
## connection's note above the list.
func quietly_on(percent: int) -> bool:
	return switch().button_pressed and not switch().disabled and slider().editable and row("Sound").help == HELP \
			and roundi(slider().value) * Fields.VOLUME_STEP == percent and saved().sound \
			and saved().sound_volume == percent and line() == entry._attempt.transport.note


## A volume of 0 is Sound off for the host: the track closes and off is sent, and a
## volume raised from 0 is a new wish. The switch and the volume are the player's.
func silent_volume(way: String) -> void:
	var volume_to := func(percent: int) -> void: entry._set_sound_volume(percent)
	fresh(true)
	await join()
	await stream(way)
	await sent([true], way + ", 0: on")
	await answer("on")
	await open_panel()
	var order := []
	track().on_close = func() -> void: order.append("close")
	sound().asked.connect(func(on: bool) -> void: order.append("ask %s" % on))
	slider().value = 0
	await sent([true, false], way + ": 0 sends off")
	check(order == ["close", "ask false"] and not playing(), "%s: the track closes, then off: %s" % [way, order])
	check(quietly_on(0), "%s: on and usable at 0, with no reason: %s" % [way, line()])
	await answer("off")
	await sent([true, false], way + ": once")
	slider().value = 10
	await sent([true, false, true], way + ": raised sends on")
	await answer("on")
	check(playing() and track().gain == 0.5 and FakeTrack.made.size() == 1 and track().opens.size() == 2,
			"%s: plays at the new volume: %s" % [way, track().gain])
	volume_to.call(20)
	await sent([true, false, true], way + ": a change above 0 sends nothing")
	check(playing() and track().gain == 0.2 and track().opens.size() == 2, "%s: it only sets the volume" % way)
	for percent: int in [0, 80, 0]:
		volume_to.call(percent)
	await sent([true, false, true, false], way + ": one record for 0, up and 0")
	await answer("off")
	await sent([true, false, true, false], way + ": the newest wish is 0")
	check(not playing(), "%s: and nothing plays" % way)
	volume_to.call(60)
	for percent: int in [0, 70, 0]:
		volume_to.call(percent)
	await sent([true, false, true, false, true], way + ": 0 waits for on's answer")
	await answer("on")
	await sent([true, false, true, false, true, false], way + ": then off")
	check(not playing() and track().opens.size() == 2, "%s: no track was opened at 0" % way)
	for percent: int in [40, 0, 30]:
		volume_to.call(percent)
	await answer("off")
	await sent([true, false, true, false, true, false, true], way + ": the newest wish is up")
	await answer("on")
	check(playing() and track().gain == 0.3, "%s: ends playing at it: %s" % [way, track().gain])
	# Switched off and on at 0 there is nothing to hear.
	volume_to.call(0)
	await answer("off")
	var before := records()
	switch().button_pressed = false
	switch().button_pressed = true
	await sent(before, way + ": off and on at 0 sends nothing")
	check(not playing() and line() == entry._attempt.transport.note, "%s: and says nothing" % way)
	entry._panel.close()
	await leave()

	# A session that starts at 0.
	await join()
	await stream(way)
	await open_panel()
	await sent([], way + ": a start at 0 asks nothing")
	check(FakeTrack.made.is_empty() and quietly_on(0), "%s: no track and no reason: %s" % [way, line()])
	volume_to.call(35)
	await sent([true], way + ": raised from the start")
	await answer("on")
	check(playing() and track().gain == 0.35, "%s: plays: %s" % [way, track().gain])
	# The host's own screen has no track, and at 0 nothing is said of it.
	entry._panel.close()
	await leave()
	saved().save_sound_volume(0)
	await join()
	await stream(way, false)
	await open_panel()
	check(line() == entry._attempt.transport.note and row("Sound").help == HELP,
			"%s: no reason at 0 on the host's own screen: %s" % [way, line()])
	volume_to.call(100)
	check(line().ends_with(Sound.OWN_SCREEN), "%s: said above 0: %s" % [way, line()])
	entry._panel.close()
	await leave()

	# 0 after `unavailable`, and after a lost track.
	await join()
	await stream(way)
	await sent([true], way + ": on")
	await answer("unavailable")
	await open_panel()
	check(line().ends_with(Sound.UNAVAILABLE), "%s: the reason: %s" % [way, line()])
	volume_to.call(0)
	check(line() == entry._attempt.transport.note and row("Sound").help == HELP,
			"%s: no reason at 0: %s" % [way, line()])
	await sent([true], way + ": the host is not sending, so 0 needs no record")
	volume_to.call(50)
	await sent([true, true], way + ": raised from 0 tries again")
	check(line() == entry._attempt.transport.note, "%s: the old reason is gone" % way)
	await answer("on")
	check(playing() and track().gain == 0.5, "%s: and plays" % way)
	track().now = track().GIVEN_UP
	await sent([true, true, false], way + ": the track is lost")
	await answer("off")
	check(line().ends_with(Sound.LOST), "%s: said: %s" % [way, line()])
	volume_to.call(0)
	check(line() == entry._attempt.transport.note, "%s: not said at 0: %s" % [way, line()])
	volume_to.call(50)
	await sent([true, true, false, true], way + ": tries again after the lost track")
	await answer("on")
	check(playing() and line() == entry._attempt.transport.note, "%s: and plays with no reason" % way)
	entry._panel.close()
	await leave()

	# Unasked at 0: the wish that follows is a new one.
	saved().save_sound_volume(0)
	await join()
	await stream(way)
	await answer("unavailable")
	await open_panel()
	check(line() == entry._attempt.transport.note, "%s: unasked at 0, nothing said: %s" % [way, line()])
	volume_to.call(100)
	await sent([true], way + ": raised asks")
	entry._panel.close()
	await leave()


func key(code: Key) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.physical_keycode = code
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()
	await process_frame


func pad(button: JoyButton) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventJoypadButton.new()
		event.button_index = button
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()
	await process_frame


## One press on the gamepad or the keyboard.
func press(with_pad: bool, button: JoyButton, code: Key) -> void:
	if with_pad:
		await pad(button)
	else:
		await key(code)


func touch(at: Vector2) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventScreenTouch.new()
		event.position = root.get_screen_transform() * at
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()
		await process_frame


func centre(control: Control, along := 0.5) -> Vector2:
	return control.get_global_transform_with_canvas() * Vector2(control.size.x * along, control.size.y / 2)


func inputs() -> void:
	for way: String in ["gamepad", "keyboard", "touch"]:
		fresh()
		await join()
		await stream()
		await open_panel()
		await frames(4)
		if way == "touch":
			await touch(centre(switch()))
			check(switch().button_pressed, "touch switches sound on")
			await sent([true], "touch")
			await touch(centre(slider(), 0.02))
			await until(func() -> bool: return saved().sound_volume < 25, "touch moves the volume", 2000)
		else:
			var pads := way == "gamepad"
			for i: int in 4:
				if root.gui_get_focus_owner() == switch():
					break
				await press(pads, JOY_BUTTON_DPAD_DOWN, KEY_DOWN)
			check(root.gui_get_focus_owner() == switch(), "%s reaches the switch: %s"
					% [way, root.gui_get_focus_owner()])
			await press(pads, JOY_BUTTON_A, KEY_ENTER)
			check(switch().button_pressed, "%s switches sound on" % way)
			await sent([true], way)
			await press(pads, JOY_BUTTON_DPAD_DOWN, KEY_DOWN)
			check(root.gui_get_focus_owner() == slider(), "%s reaches the volume: %s"
					% [way, root.gui_get_focus_owner()])
			await press(pads, JOY_BUTTON_DPAD_LEFT, KEY_LEFT)
			await until(func() -> bool: return saved().sound_volume == 95, "%s turns the volume down" % way, 2000)
		entry._panel.close()
		await leave()


## Without the switch of the environment, or a class to play with, there is no sound.
func without() -> void:
	for way: String in ["environment", "no class"]:
		fresh(true)
		if way == "environment":
			OS.set_environment("COUCHCLIENT_AUDIO", "0")
		else:
			Sound.adapter_class = &"NoSuchAudioClass"
		check(not Sound.can_play(), "%s: cannot play" % way)
		await join()
		check("audio" not in host.installed and not server.sent("join")[0].has("audio"),
				"%s: not asked: %s" % [way, host.installed])
		await stream()
		await open_panel()
		check(row("Sound") == null and row("SoundVolume") == null and line().is_empty(),
				"%s: no rows and no line: %s" % [way, line()])
		check(records().is_empty() and FakeTrack.made.is_empty() and saved().sound,
				"%s: nothing made, and the choice kept" % way)
		entry._panel.close()
		await leave()
		OS.unset_environment("COUCHCLIENT_AUDIO")
		Sound.adapter_class = &"RsAudioTrack"


func settings_files() -> void:
	fresh()
	var file := FileAccess.open(PlayerSettings.PATH, FileAccess.WRITE)
	file.store_string('{"player_name":"Ana","keep_screen_on":false,"moving_effects":false}\n')
	file.close()
	var old := saved()
	check(old.player_name == "Ana" and not old.keep_screen_on and not old.moving_effects and not old.sound
			and old.sound_volume == 100, "an older file loads, with sound off")
	check(old.save_sound(true) == OK and old.save_sound_volume(35) == OK, "saves")
	var again := saved()
	check(again.player_name == "Ana" and not again.moving_effects and again.sound and again.sound_volume == 35,
			"and reads back with the rest")
	# A directory in the file's place refuses every write.
	DirAccess.remove_absolute(PlayerSettings.PATH)
	DirAccess.make_dir_absolute(PlayerSettings.PATH)
	check(old.save_sound(false) != OK and old.save_sound_volume(70) != OK and old.save_moving_effects(true) != OK,
			"the writes fail")
	check(not old.sound and old.sound_volume == 70 and old.moving_effects, "and the choices hold until the app ends")
	check(old.save_name("Bea") != OK and old.player_name == "Ana", "a refused name is not taken up")
	check(old.save_name("Ana") == OK, "an unchanged name is not refused")
	DirAccess.remove_absolute(PlayerSettings.PATH)
	check(old.save_sound(false) == OK, "the same choice again is written")
	again = saved()
	check(not again.sound and again.sound_volume == 70 and again.moving_effects and again.player_name == "Ana",
			"with the others that were not")


func run() -> void:
	if server.listener.listen(0, "127.0.0.1") != OK:
		printerr("FAIL could not listen")
		quit(1)
		return
	process_frame.connect(server.poll)
	Sound.track_script = FakeTrack
	check(Sound.can_play(), "the installed adapter can play sound")
	check(Sound._has_web_socket(), "also over a WebSocket")
	settings_files()
	await off_at_first()
	await kept_sound_rows()
	await on_and_remembered()
	await reasons()
	await relayed()
	await quick_changes("wt")
	await quick_changes("relay")
	await unavailable_unasked()
	await unavailable_before_asking()
	await gave_up("wt")
	await gave_up("relay")
	await endings()
	await kept()
	await volume()
	await silent_volume("wt")
	await silent_volume("relay")
	await inputs()
	await without()
	check(FakeTrack.unwished == 0, "no track was ever opened while the choice was off")
	FakeTrack.made.clear()
	Sound.track_script = Sound.Track
	fresh()
	print("Session sound: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
