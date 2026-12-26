extends SceneTree
## The connection check beside a connection attempt, on a fake clock, probe and resolver.

const Scene = preload("res://shell/session/entry.tscn")
const Entry = preload("res://shell/session/entry.gd")
const Check = preload("res://shell/net/connection_check.gd")
const Discovery = preload("res://shell/net/discovery.gd")
const Help = preload("res://shell/ui/connection_help.gd")

const LOCAL := "http://192.168.1.5:13337"
const NAMED := "https://game.example:8443"


class FakeNet extends RefCounted:
	var request: Dictionary
	var reply: Variant
	var cancelled := false

	func start(text: String) -> bool:
		request = JSON.parse_string(text)
		return true

	func poll() -> Variant:
		return null if cancelled else reply

	func cancel() -> void:
		cancelled = true


class Fake extends Check.Services:
	var now := 100000
	var nets: Array[FakeNet] = []
	var names: Array[String] = []
	var status := IP.RESOLVER_STATUS_WAITING
	var addresses: Array = []
	var discoveries: Array[Discovery] = []

	func now_ms() -> int:
		return now

	func new_net() -> RefCounted:
		nets.append(FakeNet.new())
		return nets.back()

	func resolve(host: String) -> int:
		names.append(host)
		return 7

	func resolve_status(_id: int) -> IP.ResolverStatus:
		return status

	func resolve_addresses(_id: int) -> Array:
		return addresses

	func resolve_erase(_id: int) -> void:
		pass

	func new_discovery() -> Discovery:
		var discovery := Discovery.new()
		discovery.targets = []
		discoveries.append(discovery)
		return discovery


## The attempt ends when the test says.
class Held extends "res://shell/session/host.gd":
	signal answered(reply: Dictionary)

	func start(_installed: Array = ["stream"], _preference: String = "C", _current := Callable()) -> Dictionary:
		return await answered


var passed := 0
var failed := 0
var entry: Entry
var fake: Fake
var host: Held
var hosts: Array[Held] = []


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func setup() -> void:
	entry = Scene.instantiate() as Entry
	entry.get_node("HostsScreen")._discovery.targets = []
	fake = Fake.new()
	entry.check_services = fake
	root.add_child(entry)


## What `_connect_host` does, with an attempt the test holds.
func select(origin := LOCAL, host_name := "Den") -> void:
	entry._hosts.dismiss()
	entry._help.hide()
	host = Held.new(origin)
	hosts.append(host)
	entry._host = host
	entry.add_child(host)
	entry._host_name = host_name
	entry._connecting.present(host_name)
	entry._fetch(host)


## Moves the clock to `ms` after `from`, and lets the check see it.
func at(ms: int, from := 100000) -> void:
	fake.now = from + ms
	if entry._check != null:
		entry._check.tick()


func cause() -> String:
	var label := entry.get_node("%ConnectingWarning") as Label
	var found := ""
	for line: String in label.text.split("\n"):
		if label.visible and line.begins_with("Still trying. "):
			found = line
	return found


func code() -> String:
	return str(entry._help.report.get("code", "")) if entry._help.visible else ""


func verdict(value: String, certain := true, extra := {}) -> Dictionary:
	var reply := {"verdict": value, "certain": certain, "facts": {"tcp": {"result": "timeout"}}}
	reply.merge(extra, true)
	return reply


func offer() -> Dictionary:
	return {"ok": true, "selected": "C", "viewGeneration": 1, "settingsAnchor": "top-right",
		"available": [{"layer": "C", "features": [], "fallback": "", "requires": ["stream"]}]}


func finish() -> void:
	# An attempt left waiting would leak its coroutine.
	entry.return_to_hosts("")
	for held: Held in hosts:
		if is_instance_valid(held):
			held.answered.emit({"error": "cancelled"})
	hosts.clear()
	entry.free()
	entry = null


func check_offers() -> void:
	setup()
	select()
	at(999)
	host.answered.emit(offer())
	at(8000)
	check(fake.nets.is_empty() and entry._check == null and cause().is_empty(), "offer at 1 s: no check")
	finish()

	setup()
	select()
	at(1000)
	check(fake.nets.size() == 1 and fake.nets[0].request == {"host": "192.168.1.5", "port": 13337.0,
		"timeoutMs": 4500.0}, "the check starts at 1 s: %s" % [fake.nets.map(func(n: FakeNet) -> Dictionary: return n.request)])
	fake.nets[0].reply = verdict("blocked", false)
	at(5000)
	check(cause().is_empty(), "no cause before 6 s")
	host.answered.emit(offer())
	at(7000)
	check(cause().is_empty() and fake.nets[0].cancelled and entry._check == null and not entry._help.visible,
		"offer at 5 s: the check is cancelled and never seen")
	finish()


func check_stalled() -> void:
	for early: bool in [true, false]:
		setup()
		select()
		at(1000)
		if early:
			fake.nets[0].reply = verdict("blocked", false)
		at(5999)
		check(cause().is_empty(), "no cause at 5999 ms (early %s)" % early)
		at(6000)
		check(not cause().is_empty() and entry._host == host and entry._connecting.visible and not entry._help.visible,
			"a cause by 6 s while the attempt goes on (early %s): '%s'" % [early, cause()])
		check(fake.nets[0].cancelled, "the probes end by the deadline")
		host.answered.emit(offer())
		check(cause().is_empty(), "the offer removes the cause")
		finish()


func check_failures() -> void:
	setup()
	select()
	at(200)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
	check(fake.nets.size() == 1 and entry._connecting.visible and code().is_empty(),
		"a failure before the check starts it at once")
	fake.nets[0].reply = verdict("not_listening")
	at(1700)
	check(code() == "not_listening" and entry._host == null and not entry._connecting.visible
		and not entry._hosts.visible, "the help view follows the check: '%s'" % code())
	finish()

	setup()
	select()
	at(1000)
	at(3000)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
	check(code().is_empty(), "a failure waits for the running check")
	fake.nets[0].reply = verdict("nothing_there", false)
	at(3100)
	check(code() == "nothing_there", "and then explains: '%s'" % code())
	finish()

	setup()
	select()
	at(1000)
	fake.nets[0].reply = verdict("other_network", false)
	at(2000)
	at(15000)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	check(code() == "other_network", "a failure after the check explains at once: '%s'" % code())
	finish()

	for attempt: Array in [
			["tls", {"error": "unavailable", "result": HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR}],
			["game_refused", {"error": "refused", "status": 403}],
			["game_refused", {"error": "refused", "status": 429}],
			["game_refused", {"error": "refused", "status": 500}],
			["game_refused", {"error": "refused", "status": 599}],
			["not_a_host", {"error": "refused", "status": 401}],
			["not_a_host", {"error": "refused", "status": 600}],
			["not_a_host", {"error": "invalid_offer", "isOffer": false}],
			["not_a_host", {"error": "unavailable", "result": HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED}]]:
		setup()
		select()
		at(100)
		host.answered.emit(attempt[1])
		fake.nets[0].reply = verdict("reachable")
		at(200)
		check(code() == attempt[0], "%s from %s: '%s'" % [attempt[0], attempt[1], code()])
		if attempt[1].has("status"):
			check("status=%d" % attempt[1].status in Help.report_text(entry._help.report),
				"the report keeps status %d" % attempt[1].status)
		finish()

	for attempt: Array in [
			[{"error": "legacy"}, "Use the previous client or update the host."],
			[{"error": "seat_unavailable"}, "The host needs a seat choice before joining."],
			[{"error": "incompatible_version"}, Check.GENERIC],
			[{"error": "invalid_offer", "isOffer": true}, Check.GENERIC]]:
		setup()
		select()
		at(1000)
		host.answered.emit(attempt[0])
		check(entry._hosts.visible and entry._hosts._status.text == attempt[1] and not entry._help.visible
			and fake.nets[0].cancelled and entry._check == null, "%s keeps its message" % [attempt[0]])
		finish()


func check_interruptions() -> void:
	setup()
	select()
	at(1000)
	entry._connecting.cancelled.emit()
	check(entry._hosts.visible and fake.nets[0].cancelled and entry._check == null, "Cancel drops the check")
	fake.nets[0].reply = verdict("blocked", false)
	host.answered.emit({"error": "unavailable"})
	check(entry._hosts.visible and not entry._help.visible, "a cancelled attempt says nothing")
	finish()

	setup()
	select()
	at(1000)
	entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(fake.nets[0].cancelled and entry._check == null, "going to the background drops the check")
	var old := host
	old.answered.emit({"error": "unavailable"})
	check(not entry._help.visible and entry._host == old, "a suspended attempt says nothing")
	fake.now = 200000
	entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	at(999, 200000)
	check(fake.nets.size() == 1, "the deadline counts again after resume")
	at(1000, 200000)
	check(fake.nets.size() == 2 and not fake.nets[1].cancelled, "resume checks again")
	finish()

	setup()
	select()
	at(1000)
	var first := host
	entry.return_to_hosts("")
	fake.now = 103000
	select("http://192.168.1.9:13337")
	check(fake.nets[0].cancelled, "a second attempt drops the first check")
	fake.nets[0].reply = verdict("blocked", false)
	first.answered.emit({"error": "unavailable"})
	check(not entry._help.visible and entry._host == host, "the first attempt says nothing")
	at(1000, 103000)
	check(fake.nets.size() == 2 and fake.nets[1].request.host == "192.168.1.9", "the second has its own check")
	finish()


func check_moved() -> void:
	setup()
	entry._hosts.saved_hosts.remember(LOCAL, "Den")
	select()
	at(1000)
	check(fake.discoveries.size() == 1, "discovery runs during the check")
	var found := fake.discoveries[0]
	found.host_found.emit({"name": "Other", "origin": "http://192.168.1.7:13337"})
	found.host_found.emit({"name": "Den", "origin": "http://192.168.1.5:13338"})
	found.host_found.emit({"name": "Den", "origin": "http://192.168.1.9:13337"})
	fake.nets[0].reply = verdict("nothing_there", false)
	at(2000)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	check(code() == "moved" and entry._help.report.moved == {"name": "Den", "origin": "http://192.168.1.9:13337"}
		and not entry._help.report.certain and entry._host == null, "moved is offered, not taken: %s" % entry._help.report)
	finish()

	# The same name for a host that was not saved proves nothing.
	setup()
	entry._hosts.saved_hosts.forget(LOCAL)
	select()
	at(1000)
	check(fake.discoveries.is_empty(), "only a saved host can have moved")
	finish()


func check_names() -> void:
	setup()
	select(NAMED)
	at(100)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_RESOLVE})
	check(fake.names == ["game.example"] and code().is_empty(), "the name is resolved first")
	fake.status = IP.RESOLVER_STATUS_ERROR
	at(200)
	check(code() == "name_not_found" and fake.nets.is_empty(), "a name that does not resolve: '%s'" % code())
	finish()

	setup()
	select(NAMED)
	at(1000)
	fake.status = IP.RESOLVER_STATUS_DONE
	fake.addresses = ["192.168.1.5"]
	at(3000)
	check(fake.nets.size() == 1 and fake.nets[0].request.host == "192.168.1.5" and fake.nets[0].request.port == 8443.0
		and fake.nets[0].request.timeoutMs == 2900.0, "probes share what resolution left")
	fake.nets[0].reply = verdict("other_port", true, {"port": 13337})
	at(3100)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	check(code() == "unknown" and not entry._help.report.has("port"),
		"the unencrypted port is no port for HTTPS: %s" % entry._help.report)
	finish()

	for variant: Array in [[NAMED, ["192.168.1.5", "192.168.1.6"]], [NAMED, ["fd00::5"]], ["https://[fd00::5]:443", []]]:
		setup()
		select(variant[0])
		fake.addresses = variant[1]
		fake.status = IP.RESOLVER_STATUS_DONE
		at(1000)
		host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
		check(code() == "unknown" and fake.nets.is_empty()
			and entry._help.report.attempt.result == HTTPRequest.RESULT_TIMEOUT,
			"%s with %s is not probed: '%s'" % [variant[0], variant[1], code()])
		finish()

	setup()
	select(NAMED)
	at(1000)
	at(6000)
	check(not cause().is_empty(), "a resolution that hangs has a cause by 6 s")
	finish()


func check_wording() -> void:
	var titles := {}
	var texts := {}
	for value: String in Help.CODES:
		var report := {"code": value, "certain": value in ["no_network", "not_listening", "other_port",
			"os_denied", "game_refused", "not_a_host", "name_not_found", "reachable"], "origin": LOCAL, "attempt": {},
			"port": 13338, "moved": {"name": "Den", "origin": "http://192.168.1.9:13337"},
			"check": {"facts": {"source": "192.168.0.23", "host": "192.168.1.5"}}}
		titles[Help.title(report)] = value
		texts[Help.advice(report)] = value
		var said := "%s %s" % [Help.title(report), Help.advice(report)]
		check(Help.advice(report).split(" ", false).size() < 30, "%s is under 30 words" % value)
		check(report.certain or " may " in said, "%s says may: %s" % [value, said])
		var compared := {"other_network": "This device: 192.168.0.23\nGame: 192.168.1.5",
			"moved": "This device: 192.168.0.23\nGame: 192.168.1.9"}
		check(Help.addresses(report) == compared.get(value, ""), "%s compares: '%s'" % [value, Help.addresses(report)])
		if compared.has(value):
			check("192.168.0.23" not in Help.advice(report), "%s keeps the addresses out of the paragraph" % value)
			report.check = {}
			check(Help.addresses(report).is_empty(), "%s compares only two known addresses" % value)
	check(Help.title({"code": "game_refused"}) == "The game did not let this device in"
		and Help.advice({"code": "game_refused"}) == "The game answered with an error. Restart its hosting, then try again.",
		"game_refused is worded")
	check(titles.size() == Help.CODES.size() and texts.size() == Help.CODES.size(),
		"every code has its own title and text: %d, %d" % [titles.size(), texts.size()])
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://verdicts.json"))
	for name: String in vectors:
		check(vectors[name].expected.verdict in Help.CODES, "%s is worded" % vectors[name].expected.verdict)


func key(action: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = action
	event.physical_keycode = action
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func tap(action: Key) -> void:
	key(action, true)
	key(action, false)


func pad(button: JoyButton, pressed: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


## The buttons, the details and the report, from a failed attempt.
func check_view() -> void:
	setup()
	select("http://192.168.1.5:13337", "Secret Player Den")
	var copied: Array[String] = []
	entry._help.copy_text = func(text: String) -> void: copied.append(text)
	var chosen: Array[String] = []
	entry._help.connect_requested.disconnect(entry._connect_host)
	entry._help.connect_requested.connect(func(origin: String, _name: String) -> void: chosen.append(origin))
	at(1000)
	fake.nets[0].reply = verdict("other_port", true, {"port": 13338, "facts": {"host": "192.168.1.5", "port": 13337,
		"source": "192.168.1.23", "onLink": true, "tcp": {"result": "refused", "ms": 3},
		"interfaces": [{"name": "HomeWifiName", "address": "192.168.1.23", "prefix": 24, "kind": "wifi"}],
		"discovery": [{"host": "192.168.1.5", "port": 13338, "name": "Secret Player", "url": "http://secret"}],
		"ping": {"result": "not_measured", "ms": null}}})
	at(1100)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
	await process_frame
	var help := entry._help
	var action := help.get_node("%Action") as Button
	var details := help.get_node("%Details") as Button
	check(action.visible and action.text == "Use port 13338" and action.has_focus(), "the action has the focus: %s" % action.text)
	action.pressed.emit()
	help.get_node("%Retry").pressed.emit()
	check(chosen == ["http://192.168.1.5:13338", "http://192.168.1.5:13337"], "action, then retry: %s" % [chosen])
	details.pressed.emit()
	var evidence: String = help.get_node("%Evidence").text
	check("This device: 192.168.1.23 (Wi-Fi)." in evidence and "Game: 192.168.1.5, port 13337." in evidence, evidence)
	help.get_node("%Copy").pressed.emit()
	check(copied.size() == 1 and "Verdict: other_port (certain)" in copied[0]
		and "192.168.1.23/24 wifi" in copied[0], "the report: %s" % [copied])
	for private: String in ["Secret", "HomeWifiName", "secret", "res://", "user://"]:
		check(copied.size() == 1 and private not in copied[0], "the report leaves out %s" % private)
	for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = window
		for i: int in 3:
			await process_frame
		var area := (help.get_node("SafeArea") as Control).get_global_rect().grow(1)
		var back := (help.get_node("%Back") as Control).get_global_rect()
		var more := details.get_global_rect()
		var beside := is_equal_approx(back.position.y, more.position.y) and back.end.x <= more.position.x
		check(beside == (window.x > window.y) and (beside or back.end.y <= more.position.y),
			"Back and Details at %s: %s, %s" % [window, back, more])
		for unique: String in ["%Action", "%Retry", "%Back", "%Details", "%Copy"]:
			var button := help.get_node(unique) as Button
			button.grab_focus()
			await process_frame
			await process_frame
			check(button.size.y >= 44 and area.encloses(button.get_global_rect()),
				"%s in reach at %s: %s in %s" % [unique, window, button.get_global_rect(), area])
	root.size = Vector2i(1280, 720)
	for i: int in 3:
		await process_frame
	# The pair is reached from above, crossed sideways and left downwards.
	(help.get_node("%Retry") as Button).grab_focus()
	tap(KEY_DOWN)
	var back_button := help.get_node("%Back") as Button
	check(back_button.has_focus() or details.has_focus(), "down reaches the pair")
	back_button.grab_focus()
	tap(KEY_RIGHT)
	check(details.has_focus(), "right from Back")
	tap(KEY_LEFT)
	check(back_button.has_focus(), "left from Details")
	for button: Button in [back_button, details]:
		button.grab_focus()
		tap(KEY_DOWN)
		check(help.get_node("%Copy").has_focus(), "down from %s" % button.text)
	# The details under the last button are read by moving on down.
	(help.get_node("%Copy") as Button).grab_focus()
	await process_frame
	await process_frame
	var scroll := help.get_node("%Scroll") as ScrollContainer
	var before := scroll.scroll_vertical
	key(KEY_DOWN, true)
	key(KEY_DOWN, false)
	await process_frame
	check(scroll.scroll_vertical > before and help.get_node("%Copy").has_focus(),
		"down reads past the last button: %d to %d" % [before, scroll.scroll_vertical])
	# Gamepad B goes back once, and its release does not reach the hosts screen.
	pad(JOY_BUTTON_B, true)
	check(not help.visible and entry._hosts.visible, "B goes back")
	check(help.gamepad.holds_back_button(), "the B press is held")
	pad(JOY_BUTTON_B, false)
	check(not help.gamepad.holds_back_button(), "and released")
	help.present(help.report, "Den")
	entry._hosts.dismiss()
	key(KEY_ESCAPE, true)
	key(KEY_ESCAPE, false)
	check(not help.visible and entry._hosts.visible, "Escape goes back")
	help.present(help.report, "Den")
	entry._hosts.dismiss()
	entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not help.visible and entry._hosts.visible, "Back goes back")
	finish()


## The two addresses stand on their own lines under the paragraph.
func check_compared() -> void:
	setup()
	select()
	at(1000)
	fake.nets[0].reply = verdict("other_network", false, {"facts": {"source": "192.168.0.23", "host": "192.168.1.5"}})
	at(1100)
	host.answered.emit({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	var label := entry._help.get_node("%Addresses") as Label
	var advice := entry._help.get_node("%Advice") as Label
	for i: int in 3:
		await process_frame
	check(label.visible and label.text == "This device: 192.168.0.23\nGame: 192.168.1.5"
		and label.get_line_count() == 2 and label.get_global_rect().position.y >= advice.get_global_rect().end.y,
		"two lines under the paragraph: %d '%s'" % [label.get_line_count(), label.text])
	entry._help.present({"code": "blocked", "certain": false, "origin": LOCAL, "check": {}, "attempt": {}}, "Den")
	check(not label.visible, "other causes compare nothing")
	finish()


## Through the real binding and request: a port with nothing on it is refused. An
## HTTPS origin keeps a game listening on this machine's search ports out of it.
func check_refused() -> void:
	var server := TCPServer.new()
	server.listen(0, "127.0.0.1")
	var port := server.get_local_port()
	server.stop()
	setup()
	entry.check_services = Check.Services.new()
	entry._hosts.dismiss()
	entry._connect_host("https://127.0.0.1:%d" % port, "Closed")
	var deadline := Time.get_ticks_msec() + 10000
	while not entry._help.visible and Time.get_ticks_msec() < deadline:
		await process_frame
	check(code() == "not_listening" and entry._help.get_node("%Title").text == "No game is waiting there",
		"a closed port: %s" % entry._help.report)
	finish()


## The help view with every text size doubled, as a large-text setting would give.
func enlarge() -> void:
	var theme := entry._help.theme.duplicate() as Theme
	theme.default_font_size *= 2
	for type: String in theme.get_font_size_type_list():
		for item: String in theme.get_font_size_list(type):
			theme.set_font_size(item, type, theme.get_font_size(item, type) * 2)
	entry._help.theme = theme


func settle() -> void:
	for i: int in 4:
		await process_frame


func moved_report(address: String, host_name: String) -> Dictionary:
	return {"code": "moved", "certain": false, "origin": LOCAL, "attempt": {},
		"moved": {"name": host_name, "origin": address},
		"check": {"facts": {"source": "192.168.1.23", "host": "192.168.1.5", "tcp": {"result": "timeout", "ms": 4500},
			"discovery": [], "ping": {"result": "no_answer"}}}}


func in_view(control: Control) -> bool:
	return (entry._help.get_node("%Scroll") as Control).get_global_rect().grow(4).encloses(control.get_global_rect())


## An advertised name is as long as its sender likes, and a button out of view is
## not pressed unseen.
func check_unseen() -> void:
	var long_name := "WWW ".repeat(125) + "A"
	var words := Help.advice(moved_report("http://192.168.1.9:13337", long_name)).split(" ", false).size()
	check(words < 30, "moved stays under 30 words with any name: %d" % words)
	root.size = Vector2i(1280, 720)
	for input: String in ["A", "Enter"]:
		setup()
		entry._hosts.dismiss()
		var help := entry._help
		var chosen: Array[String] = []
		help.connect_requested.disconnect(entry._connect_host)
		help.connect_requested.connect(func(origin: String, _name: String) -> void: chosen.append(origin))
		enlarge()
		help.present(moved_report("http://192.168.1.9:13337", "Living Room Computer"), "Living Room Computer")
		await settle()
		var action := help.get_node("%Action") as Button
		check(action.has_focus() and not in_view(action), "%s: the action starts out of view: %s" % [input,
			action.get_global_rect()])
		var press := func() -> void:
			if input == "A":
				pad(JOY_BUTTON_A, true)
				pad(JOY_BUTTON_A, false)
			else:
				tap(KEY_ENTER)
		press.call()
		await settle()
		check(chosen.is_empty() and in_view(action), "the first %s only brings it into view: %s, %s" % [input, chosen,
			action.get_global_rect()])
		press.call()
		check(chosen == ["http://192.168.1.9:13337"], "the second %s acts once: %s" % [input, chosen])
		finish()


## A manual entry is named by its address, which the other port replaces.
func check_port_name() -> void:
	for variant: Array in [[LOCAL, "http://192.168.1.5:13338"], ["Den", "Den"]]:
		setup()
		var chosen: Array = []
		entry._help.connect_requested.disconnect(entry._connect_host)
		entry._help.connect_requested.connect(func(origin: String, host_name: String) -> void:
			chosen.append([origin, host_name]))
		entry._help.present({"code": "other_port", "certain": true, "port": 13338, "origin": LOCAL, "check": {},
			"attempt": {}}, variant[0])
		entry._help.get_node("%Action").pressed.emit()
		check(chosen == [["http://192.168.1.5:13338", variant[1]]], "the other port of %s: %s" % [variant[0], chosen])
		finish()


func check_report_names() -> void:
	var origin := "https://alex-laptop.local:443"
	for facts: Dictionary in [{}, {"host": "192.168.1.7"}]:
		var text := Help.report_text({"code": "name_not_found", "certain": true, "origin": origin,
			"check": {"facts": facts}, "attempt": {}})
		var shown := "Game: %s, port 443." % facts.get("host", "a host name")
		check("alex-laptop" not in text and shown in text, "the report names no host (%s): %s" % [facts, text])
	var literal := Help.report_text({"code": "blocked", "certain": false, "origin": LOCAL, "check": {}, "attempt": {}})
	check("Game: 192.168.1.5, port 13337." in literal, "a literal address stays: %s" % literal)


## An error page over the body limit, served to the real request.
func check_oversized() -> void:
	for variant: Array in [[403, "game_refused"], [429, "game_refused"], [503, "game_refused"], [200, "not_a_host"],
			[404, "not_a_host"]]:
		var server := TCPServer.new()
		server.listen(0, "127.0.0.1")
		setup()
		entry._hosts.dismiss()
		entry._connect_host("http://127.0.0.1:%d" % server.get_local_port(), "Den")
		var peer: StreamPeerTCP = null
		var deadline := Time.get_ticks_msec() + 5000
		while peer == null and Time.get_ticks_msec() < deadline:
			await process_frame
			if server.is_connection_available():
				peer = server.take_connection()
		var body := "x".repeat(16385)
		var head := "HTTP/1.1 %d Reply\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [variant[0], body.length()]
		while peer != null and peer.get_available_bytes() == 0 and Time.get_ticks_msec() < deadline:
			await process_frame
			peer.poll()
		if peer != null:
			peer.put_data((head + body).to_ascii_buffer())
		# The fake check settles once the request has failed.
		while entry._host != null and not entry._help.visible and Time.get_ticks_msec() < deadline:
			await process_frame
			at(1000)
			if not fake.nets.is_empty():
				fake.nets[0].reply = verdict("reachable")
		check(code() == variant[1], "an oversized HTTP %d: '%s' %s" % [variant[0], code(),
			entry._help.report.get("attempt")])
		server.stop()
		finish()


## A port the probes found does not outlive the verdict that named it.
func check_replaced_port() -> void:
	for attempt: Array in [["game_refused", 503], ["not_a_host", 400]]:
		setup()
		select()
		at(1000)
		fake.nets[0].reply = verdict("other_port", true, {"port": 13338})
		at(1100)
		host.answered.emit({"error": "refused", "status": attempt[1]})
		await process_frame
		var action := entry._help.get_node("%Action") as Button
		check(code() == attempt[0] and not entry._help.report.has("port") and not action.visible
			and (entry._help.get_node("%Retry") as Button).has_focus(),
			"HTTP %d after another port: '%s' %s %s" % [attempt[1], code(), entry._help.report.get("port"), action.visible])
		finish()


func check_large_action() -> void:
	root.size = Vector2i(1080, 2400)
	setup()
	entry._hosts.dismiss()
	var help := entry._help
	enlarge()
	help.present(moved_report("http://192.168.100.123:13338", "Den"), "Den")
	await settle()
	var action := help.get_node("%Action") as Button
	var area := (help.get_node("SafeArea") as Control).get_global_rect().grow(1)
	for node: Control in [action, help.get_node("%Column")]:
		var rect := node.get_global_rect()
		check(rect.position.x >= area.position.x and rect.end.x <= area.end.x,
			"large text keeps %s inside: %s in %s" % [node.name, rect, area])
	var box := action.get_theme_stylebox("normal")
	var width := action.size.x - box.get_margin(SIDE_LEFT) - box.get_margin(SIDE_RIGHT)
	var needed := action.get_theme_font("font").get_multiline_string_size(action.text, HORIZONTAL_ALIGNMENT_CENTER,
		width, action.get_theme_font_size("font_size")).y
	check(not action.clip_text and action.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING
		and action.size.y >= needed, "large text is drawn whole: %s needs %s" % [action.size, needed])
	finish()
	root.size = Vector2i(1280, 720)


func check_moved_evidence() -> void:
	var report := moved_report("http://192.168.1.9:13337", "Secret Player")
	for text: String in ["\n".join(Help.evidence(report)), Help.report_text(report)]:
		check("A game with the same name answered at 192.168.1.9, port 13337." in text
			and "Game search at the old address: no answer." in text
			and "Ping to the old address: no answer." in text and "Secret" not in text, "moved evidence: %s" % text)


func run() -> void:
	check_wording()
	check_report_names()
	check_moved_evidence()
	await check_unseen()
	check_port_name()
	await check_oversized()
	await check_replaced_port()
	await check_large_action()
	await check_view()
	await check_compared()
	await check_refused()
	check_offers()
	check_stalled()
	check_failures()
	check_interruptions()
	check_moved()
	check_names()
	print("Connection check: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
