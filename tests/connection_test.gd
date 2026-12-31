extends SceneTree
## The connection check beside a connection attempt, on a fake clock, probe and resolver.

const Scene = preload("res://shell/session/entry.tscn")
const Entry = preload("res://shell/session/entry.gd")
const Check = preload("res://shell/net/connection_check.gd")
const Discovery = preload("res://shell/net/discovery.gd")
const Help = preload("res://shell/ui/connection_help.gd")

const LOCAL := "http://192.168.1.5:13337"
## Further addresses that a link lists for the same game.
const OTHER := "http://10.0.0.3:13337"
const THIRD := "http://10.0.0.4:13337"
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


## One connection of the address race, which the test opens or refuses.
class FakeProbe extends Check.Probe:
	var address := ""
	var state := StreamPeerTCP.STATUS_CONNECTING
	var closed := false

	func open(host: String, port: int) -> void:
		address = "%s:%d" % [host, port]

	func status() -> StreamPeerTCP.Status:
		return state

	func close() -> void:
		closed = true


class Fake extends Check.Services:
	var now := 100000
	var nets: Array[FakeNet] = []
	var names: Array[String] = []
	var status := IP.RESOLVER_STATUS_WAITING
	## The status of a single lookup, over `status`.
	var statuses := {}
	var erased: Array[int] = []
	var addresses: Array = []
	var discoveries: Array[Discovery] = []
	var probes: Array[FakeProbe] = []

	func new_probe() -> Check.Probe:
		probes.append(FakeProbe.new())
		return probes.back()

	func now_ms() -> int:
		return now

	func new_net() -> RefCounted:
		nets.append(FakeNet.new())
		return nets.back()

	func resolve(host: String) -> int:
		names.append(host)
		return 6 + names.size()

	func resolve_status(id: int) -> IP.ResolverStatus:
		return statuses.get(id, status)

	func resolve_addresses(_id: int) -> Array:
		return addresses

	func resolve_erase(id: int) -> void:
		erased.append(id)

	func new_discovery() -> Discovery:
		var discovery := Discovery.new()
		discovery.targets = []
		discoveries.append(discovery)
		return discovery


## Stands in for Android's multicast lock.
class FakeLock extends "res://shell/net/multicast_lock.gd":
	var acquired := 0
	var released := 0

	func acquire() -> void:
		acquired += 1

	func release() -> void:
		released += 1


## The system's Wi-Fi page, as on Android.
class FakeWifi extends "res://shell/net/wifi_settings.gd":
	var opened := 0

	func can_open() -> bool:
		return true

	func open() -> void:
		opened += 1


## Each attempt's request ends when the test says, with a reply of its own.
class Held extends "res://shell/session/host.gd":
	class Request:
		signal answered(reply: Dictionary)
		var origin: String

	var requests: Array[Request] = []

	func start(_installed: Array = ["stream"], _preference: String = "C", _current := Callable()) -> Dictionary:
		var request := Request.new()
		request.origin = origin
		requests.append(request)
		return await request.answered

	## Answers the last request, or another one.
	func answer(reply: Dictionary, index := -1) -> void:
		requests[index].answered.emit(reply)


## A session that records the input it is given.
class Played extends "res://shell/session/attempt.gd":
	var seen: Array[float] = []

	func forward(input: InputEvent) -> void:
		if input is InputEventJoypadMotion:
			seen.append(snappedf((input as InputEventJoypadMotion).axis_value, 0.01))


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


func setup(lock: FakeLock = null) -> void:
	# Lookups that an earlier fake left waiting.
	Check._abandoned.clear()
	entry = Scene.instantiate() as Entry
	# A port of its own, so that no host on the network is heard.
	entry.announcements.port = 0
	if lock != null:
		entry.announcements.lock = lock
	entry.get_node("HostsScreen")._discovery.targets = []
	fake = Fake.new()
	entry.check_services = fake
	root.add_child(entry)
	entry._hosts.settings.session_name = "Alex"
	entry._hosts.settings.auto_join = false


## What `_connect_host` does, with an attempt the test holds.
func select(origin := LOCAL, host_name := "Den") -> void:
	entry._hosts.dismiss()
	entry._help.hide()
	host = Held.new(origin)
	hosts.append(host)
	entry._host = host
	entry.add_child(host)
	entry._host_name = host_name
	entry._may_report = true
	entry._connecting.present(host_name)
	entry._fetch(host)


## Moves the clock to `ms` after `from`, and lets the check see it.
func at(ms: int, from := 100000) -> void:
	fake.now = from + ms
	if entry._race != null:
		entry._race.tick()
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


## Ends each request still waiting. A host that left is freed a frame later, so this comes
## before that frame.
func answer_held() -> void:
	for held: Held in hosts:
		if is_instance_valid(held):
			for index: int in held.requests.size():
				held.answer({"error": "cancelled"}, index)


func finish() -> void:
	# An attempt left waiting would leak its coroutine.
	entry.return_to_hosts("")
	answer_held()
	hosts.clear()
	entry.free()
	entry = null


func check_offers() -> void:
	setup()
	select()
	at(999)
	host.answer(offer())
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
	host.answer(offer())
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
		host.answer(offer())
		check(cause().is_empty(), "the offer removes the cause")
		finish()


## What the probes find for a host that no subnet of this device holds.
func elsewhere(source := "192.168.1.154", kind := "wifi", vpn := false, game := "192.168.0.2") -> Dictionary:
	var interfaces := [{"name": "a", "address": source, "prefix": 24, "kind": kind}]
	if vpn:
		interfaces.append({"name": "tun0", "address": "10.8.0.2", "prefix": 24, "kind": "vpn"})
	return verdict("other_network", false, {"facts": {"host": game, "source": source, "interfaces": interfaces,
		"onLink": false, "tcp": {"result": "timeout", "ms": 1500}}})


## Another network opens the help view from 3 s; every other cause is a line from 6 s.
func check_early() -> void:
	setup()
	select()
	at(1000)
	fake.nets[0].reply = elsewhere()
	at(2500)
	at(2999)
	check(cause().is_empty() and not entry._help.visible, "nothing before 3 s, whatever the probes know")
	at(3000)
	check(code() == "other_network" and still() == "Still trying to connect." and cause().is_empty()
		and entry._host == host and entry._connecting.visible,
		"another network opens the view at 3 s: '%s' '%s'" % [code(), still()])
	finish()

	setup()
	select()
	at(1000)
	at(3500)
	check(cause().is_empty() and not entry._help.visible, "no cause while the probes run")
	fake.nets[0].reply = elsewhere()
	at(3600)
	check(code() == "other_network", "then the view opens as soon as they are done")
	finish()

	# A host inside a subnet of this device, though the route misses it.
	var inside := elsewhere("192.168.1.154", "wifi", false, "192.168.1.5")
	var tunnel := elsewhere("192.168.1.154", "wifi", true, "10.8.0.9")
	for reply: Dictionary in [inside, tunnel, verdict("vpn", false), verdict("blocked", false),
			verdict("other_network", false)]:
		setup()
		select()
		at(1000)
		fake.nets[0].reply = reply
		at(3000)
		at(5999)
		check(cause().is_empty() and not entry._help.visible,
			"%s with %s waits for 6 s: '%s' '%s'" % [reply.verdict, reply.facts.get("host"), cause(), code()])
		at(6000)
		check(not cause().is_empty() and not entry._help.visible, "%s is a line at 6 s" % reply.verdict)
		finish()


func still() -> String:
	var line := entry._help.get_node_or_null("%Still") as Label
	return line.text if line != null and line.is_visible_in_tree() else ""


## An attempt that has run for 3 s on another network.
func open_running(origin := LOCAL, page: FakeWifi = null) -> void:
	setup()
	if page != null:
		entry._help.wifi = page
	select(origin)
	at(1000)
	fake.nets[0].reply = elsewhere()
	at(3000)


func session_hosts() -> int:
	return entry.get_children().filter(func(node: Node) -> bool: return node is Entry.SessionHost).size()


func checks() -> int:
	return entry.find_children("*", "", true, false).filter(func(node: Node) -> bool: return node is Check).size()


func click(at_point: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = root.get_final_transform() * at_point
	event.global_position = event.position
	event.pressed = pressed
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func touch(at_point: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.position = root.get_final_transform() * at_point
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func tilt(value: float) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = JOY_AXIS_LEFT_Y
	event.axis_value = value
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func repeat(action: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = action
	event.physical_keycode = action
	event.pressed = true
	event.echo = true
	Input.parse_input_event(event)
	Input.flush_buffered_events()


## A stick or a direction key held on the view stays the view's until it is let go.
func check_running_held() -> void:
	for away: bool in [false, true]:
		# A saved name with automatic join skips the form.
		open_running("https://192.168.0.2:8443")
		entry._hosts.settings.auto_join = true
		await settle()
		var help := entry._help
		tilt(0.84)
		check((help.get_node("%Back") as Button).has_focus(), "a tilt moves on the view: %s" % root.gui_get_focus_owner())
		if away:
			# The samples that would centre the stick may never arrive.
			notification(MainLoop.NOTIFICATION_APPLICATION_FOCUS_OUT)
			notification(MainLoop.NOTIFICATION_APPLICATION_FOCUS_IN)
		host.answer(offer())
		check(not help.visible and not entry._selection.visible, "and the join is direct")
		# What the session does once it has a picture.
		var played := Played.new()
		entry.add_child(played)
		played.set_process(false)
		entry._attempt = played
		entry._playing = true
		entry._connecting.hide()
		tilt(0.86)
		tilt(0.0)
		if away:
			check(played.seen == [0.86, 0.0], "a tilt from before the app left is forgotten: %s" % [played.seen])
		else:
			check(played.seen.is_empty(), "a tilt held on the view does not reach the game: %s" % [played.seen])
			tilt(0.84)
			tilt(0.0)
			check(played.seen == [0.84, 0.0], "a new tilt does: %s" % [played.seen])
		finish()

	for action: Key in [KEY_DOWN, KEY_TAB]:
		var name := OS.get_keycode_string(action)
		# With the Wi-Fi button there are two moves to make downwards.
		open_running(LOCAL, FakeWifi.new())
		await settle()
		var help := entry._help
		key(action, true)
		var first := root.gui_get_focus_owner()
		repeat(action)
		var second := root.gui_get_focus_owner()
		check(first != second and second != null and help.is_ancestor_of(second),
			"a held %s repeats on the view: %s then %s" % [name, first, second])
		host.answer(offer())
		await settle()
		var join := entry._selection.get_node("%Join") as Button
		check(join.has_focus(), "the name form follows (%s)" % name)
		repeat(action)
		check(join.has_focus(), "a held %s does not move it: %s" % [name, root.gui_get_focus_owner()])
		key(action, false)
		check(join.has_focus(), "nor its release (%s)" % name)
		join.grab_focus()
		tap(action)
		check((entry._selection.get_node("%Cancel") as Button).has_focus(), "a new %s does" % name)
		finish()


## A request that fails after a return, before the probes are done: the attempt has ended.
func check_running_ended() -> void:
	for next: String in ["the same cause", "another cause"]:
		open_running()
		await settle()
		var help := entry._help
		var retry := help.get_node("%Retry") as Button
		var scroll := help.get_node("%Scroll") as ScrollContainer
		background()
		foreground()
		at(1000, 200000)
		(help.get_node("%Details") as Button).pressed.emit()
		retry.grab_focus()
		await settle()
		var scrolled := scroll.scroll_vertical
		host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
		check(help.visible and code() == "other_network" and still().is_empty() and retry.has_focus()
			and (help.get_node("%Evidence") as Control).visible and scroll.scroll_vertical == scrolled
			and entry._check != null and not fake.nets[1].cancelled,
			"the line goes with the request (%s): '%s' '%s'" % [next, code(), still()])
		background()
		foreground()
		check(host.requests.size() == 2 and fake.nets.size() == 2 and not fake.nets[1].cancelled
			and entry._check != null and help.visible and still().is_empty(),
			"another return starts nothing (%s): %d requests" % [next, host.requests.size()])
		fake.nets[1].reply = elsewhere() if next == "the same cause" else verdict("blocked", false)
		at(6000, 200000)
		var expected := "other_network" if next == "the same cause" else "blocked"
		check(help.visible and code() == expected and still().is_empty() and entry._host == null
			and entry._check == null and not entry._connecting.visible
			and "The request: could not connect." in (help.get_node("%Evidence") as Label).text,
			"and the check explains (%s): '%s' %s" % [next, code(), entry._host])
		finish()


## A report that has changed is not the one that was copied.
func check_running_copy() -> void:
	open_running()
	await settle()
	var help := entry._help
	var copy := help.get_node("%Copy") as Button
	var copied: Array[String] = []
	help.copy_text = func(text: String) -> void: copied.append(text)
	(help.get_node("%Details") as Button).pressed.emit()
	copy.grab_focus()
	copy.pressed.emit()
	help.revise(help.report, true)
	check(copy.text == "Report copied", "the same report stays copied: '%s'" % copy.text)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	await settle()
	check(help.visible and copy.text == "Copy report" and copy.has_focus() and copied.size() == 1
		and (help.get_node("%Evidence") as Control).visible,
		"a changed report is offered again: '%s', %d copies" % [copy.text, copied.size()])
	copy.pressed.emit()
	check(copied.size() == 2 and "The request: timed out." in copied[1], "with what has happened since")
	finish()


## The view over a running attempt, and what is behind it.
func check_running_view() -> void:
	open_running()
	await settle()
	var help := entry._help
	var cancel := entry._connecting.get_node("%Cancel") as Button
	var cancelled: Array[bool] = []
	entry._connecting.cancelled.connect(func() -> void: cancelled.append(true))
	check(help.visible and entry._connecting.visible and cancel.get_focus_mode_with_override() == Control.FOCUS_NONE,
		"the connecting view takes no focus")
	for action: Key in [KEY_DOWN, KEY_DOWN, KEY_DOWN, KEY_UP, KEY_TAB, KEY_TAB, KEY_TAB, KEY_TAB, KEY_TAB]:
		tap(action)
		var focused := root.gui_get_focus_owner()
		check(focused != null and help.is_ancestor_of(focused), "focus stays on the view: %s" % focused)
	var spot := cancel.get_global_rect().get_center()
	click(spot, true)
	click(spot, false)
	check(cancelled.is_empty(), "nor a click")
	finish()

	# With the Wi-Fi button the view is at its tallest, and still needs no scrolling.
	setup()
	entry._help.wifi = FakeWifi.new()
	select()
	at(1000)
	fake.nets[0].reply = elsewhere()
	at(3000)
	for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = window
		await settle()
		var bar := (entry._help.get_node("%Scroll") as ScrollContainer).get_v_scroll_bar()
		check(not still().is_empty() and not bar.visible and in_view(entry._help.get_node("%Title") as Control)
			and in_view(entry._help.get_node("%Details") as Control),
			"nothing to scroll while running at %s: %d in %d" % [window, bar.max_value, bar.page])
		if window.y > window.x:
			var retry := (entry._help.get_node("%Retry") as Control).get_global_rect()
			var back := (entry._help.get_node("%Back") as Control).get_global_rect()
			var details := (entry._help.get_node("%Details") as Control).get_global_rect()
			var gaps := [back.position.y - retry.end.y, details.position.y - back.end.y]
			check(is_equal_approx(gaps[0], gaps[1]), "the buttons are evenly spaced: %s" % [gaps])
	root.size = Vector2i(1280, 720)
	finish()


func check_running_success() -> void:
	open_running()
	at(4000)
	var shown := entry._help.visible
	var running := entry._check
	host.answer(offer())
	check(shown and not entry._help.visible and entry._selection.visible and entry._host == host
		and entry._check == null and running != null and running.is_queued_for_deletion()
		and entry._hosts.saved_hosts.list().any(func(saved: Dictionary) -> bool: return saved.origin == LOCAL),
		"success at 4 s closes the view and goes on")
	at(20000)
	check(not entry._help.visible, "and it stays closed")
	finish()


## A press begun on the view acts neither on what follows a success nor on a view
## presented anew for another cause.
func check_running_presses() -> void:
	for next: String in ["success", "another cause", "a cause for the connecting view"]:
		for input: String in ["mouse", "touch", "key", "pad"]:
			var label := "%s, then %s" % [input, next]
			open_running()
			if next == "a cause for the connecting view":
				# Only the check after a return to the app has a later word to say.
				background()
				foreground()
				at(1000, 200000)
				fake.nets[1].reply = verdict("blocked", false)
			await settle()
			var help := entry._help
			# A view presented anew leaves only its default button focused, which is where a held
			# press would still answer. A gamepad press acts at once, so it goes to a button that
			# keeps the view.
			var held := "%Back" if next == "success" else "%Retry"
			var button := help.get_node("%Details" if input == "pad" else held) as Button
			button.grab_focus()
			await settle()
			var spot := button.get_global_rect().get_center()
			match input:
				"mouse": click(spot, true)
				"touch": touch(spot, true)
				"key": key(KEY_ENTER, true)
				"pad": pad(JOY_BUTTON_A, true)
			# The engine releases a button that is hidden while held, which presses it, unless the
			# last event was used. Any stray one while it is held is not.
			tap(KEY_F13)
			check((help.get_node("%Evidence") as Control).visible if input == "pad" else button.is_pressed(),
				"the press is on the view (%s)" % label)
			var picked: Array[String] = []
			for unique: String in ["%Join", "%Cancel"]:
				(entry._selection.get_node(unique) as Button).pressed.connect(func() -> void: picked.append(unique))
			if next == "success":
				host.answer(offer())
				await settle()
				check(entry._selection.visible and not help.visible,
					"the name form follows (%s)" % label)
				spot = (entry._selection.get_node("%Join") as Button).get_global_rect().get_center()
			elif next == "a cause for the connecting view":
				at(6000, 200000)
				await settle()
				check(not help.visible and entry._connecting.visible and not cause().is_empty(),
					"the connecting view follows (%s): '%s'" % [label, cause()])
				spot = (entry._connecting.get_node("%Cancel") as Button).get_global_rect().get_center()
			else:
				host.answer({"error": "refused", "status": 503})
				await settle()
				check(code() == "game_refused", "another cause follows (%s): '%s'" % [label, code()])
				spot = button.get_global_rect().get_center()
			match input:
				"mouse": click(spot, false)
				"touch": touch(spot, false)
				"key":
					var echo := InputEventKey.new()
					echo.keycode = KEY_ENTER
					echo.physical_keycode = KEY_ENTER
					echo.pressed = true
					echo.echo = true
					Input.parse_input_event(echo)
					key(KEY_ENTER, false)
				"pad": pad(JOY_BUTTON_A, false)
			await settle()
			if next == "success":
				check(picked.is_empty() and entry._host == host and entry._offered_generation == 1
					and entry._selection.visible and not entry._hosts.visible,
					"the release does nothing (%s): %s" % [label, picked])
			elif next == "a cause for the connecting view":
				check(entry._connecting.visible and not help.visible and entry._host == host and not entry._hosts.visible,
					"the release does nothing (%s)" % label)
			else:
				check(help.visible and entry._host == null and not entry._hosts.visible,
					"the release does nothing (%s)" % label)
			finish()


func check_running_failure() -> void:
	open_running()
	await settle()
	var help := entry._help
	var scroll := help.get_node("%Scroll") as ScrollContainer
	var retry := help.get_node("%Retry") as Button
	var copy := help.get_node("%Copy") as Button
	(help.get_node("%Details") as Button).pressed.emit()
	await settle()
	copy.grab_focus()
	await settle()
	scroll.scroll_vertical = 40
	await settle()
	var scrolled := scroll.scroll_vertical
	var place := retry.get_global_rect()
	at(15000)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	await settle()
	check(help.visible and code() == "other_network" and still().is_empty() and entry._host == null
		and entry._check == null and not entry._connecting.visible,
		"the same cause: the view stays without the line: '%s' '%s'" % [code(), still()])
	check(scrolled > 0 and scroll.scroll_vertical == scrolled and copy.has_focus() and copy.is_visible_in_tree()
		and retry.get_global_rect() == place, "as the player left it: %d to %d, %s to %s"
		% [scrolled, scroll.scroll_vertical, place, retry.get_global_rect()])
	check("The request: timed out." in (help.get_node("%Evidence") as Label).text,
		"with the evidence of the request: %s" % (help.get_node("%Evidence") as Label).text)
	finish()

	open_running()
	await settle()
	help = entry._help
	var shown := help.visible
	(help.get_node("%Details") as Button).pressed.emit()
	(help.get_node("%Copy") as Button).grab_focus()
	await settle()
	host.answer({"error": "refused", "status": 503})
	await settle()
	check(shown and help.visible and code() == "game_refused" and still().is_empty() and entry._host == null
		and not (help.get_node("%Evidence") as Control).visible
		and (help.get_node("%Scroll") as ScrollContainer).scroll_vertical == 0
		and (help.get_node("%Retry") as Button).has_focus(),
		"another cause is presented anew: '%s' '%s'" % [code(), still()])
	finish()

	open_running()
	shown = entry._help.visible
	host.answer({"error": "legacy"})
	check(shown and entry._hosts.visible and not entry._help.visible and entry._host == null
		and entry._hosts._status.text == "Use the previous client or update the host.",
		"a kept message goes to the hosts: '%s'" % entry._hosts._status.text)
	finish()


func check_running_again() -> void:
	# The new attempt is a real one, to a port that takes its request and never answers.
	var server := TCPServer.new()
	server.listen(0, "127.0.0.1")
	var origin := "http://127.0.0.1:%d" % server.get_local_port()
	open_running(origin)
	await settle()
	var old := host
	var old_check := entry._check
	fake.now = 104000
	check((entry._help.get_node("%Retry") as Button).has_focus() and not still().is_empty(),
		"Try again is offered while running")
	tap(KEY_ENTER)
	var new: Node = entry._host
	check(new != null and new != old and old.is_queued_for_deletion() and entry._check != old_check
		and old_check.is_queued_for_deletion() and entry._connecting.visible and not entry._help.visible,
		"Try again drops the old attempt")
	old.answer(offer())
	check(entry._host == new and not entry._selection.visible,
		"whose reply changes nothing")
	var taken: Array[StreamPeerTCP] = []
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if server.is_connection_available():
			taken.append(server.take_connection())
			# A moment for any second request.
			deadline = mini(deadline, Time.get_ticks_msec() + 300)
	at(1000, 104000)
	check(taken.size() == 1 and session_hosts() == 1 and checks() == 1 and fake.nets.size() == 2
		and not fake.nets[1].cancelled, "for one new attempt and one new check: %d, %d, %d, %d"
		% [taken.size(), session_hosts(), checks(), fake.nets.size()])
	# The real request ends before the screen goes, or its coroutine is left waiting.
	for peer: StreamPeerTCP in taken:
		peer.disconnect_from_host()
	server.stop()
	fake.nets[1].reply = verdict("reachable")
	deadline = Time.get_ticks_msec() + 5000
	while entry._host != null and Time.get_ticks_msec() < deadline:
		await process_frame
		at(1100, 104000)
	finish()


func check_running_back() -> void:
	for way: String in ["Back", "Escape", "gamepad B", "Android Back", "Android Back over a held Try again"]:
		open_running()
		await settle()
		var old := host
		var running := entry._check
		check(entry._help.visible, "the view is open (%s)" % way)
		match way:
			"Back":
				(entry._help.get_node("%Back") as Button).grab_focus()
				tap(KEY_ENTER)
			"Escape":
				tap(KEY_ESCAPE)
			"gamepad B":
				pad(JOY_BUTTON_B, true)
				pad(JOY_BUTTON_B, false)
			"Android Back":
				entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
			"Android Back over a held Try again":
				var spot := (entry._help.get_node("%Retry") as Button).get_global_rect().get_center()
				click(spot, true)
				tap(KEY_F13)
				entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
				click(spot, false)
		check(entry._hosts.visible and not entry._help.visible and entry._host == null and entry._check == null
			and old.is_queued_for_deletion() and running != null and running.is_queued_for_deletion(),
			"%s ends the attempt and shows the hosts" % way)
		old.answer(offer())
		at(20000)
		await settle()
		check(entry._hosts.visible and not entry._help.visible and not entry._selection.visible
			and session_hosts() == 0 and checks() == 0 and fake.nets.size() == 1,
			"%s: a late reply changes nothing" % way)
		finish()


## To the Wi-Fi page and back, while the attempt runs behind the view.
func check_running_return() -> void:
	for next: String in ["success", "the same cause", "the same cause, in a subnet", "another cause"]:
		var page := FakeWifi.new()
		open_running(LOCAL, page)
		await settle()
		var help := entry._help
		var action := help.get_node("%Action") as Button
		var retry := help.get_node("%Retry") as Button
		action.grab_focus()
		action.pressed.emit()
		background()
		check(page.opened == 1 and help.visible and not still().is_empty() and entry._check == null
			and fake.nets[0].cancelled, "the view stays open in the background (%s)" % next)
		foreground()
		check(help.visible and not still().is_empty() and retry.has_focus() and entry._host == host
			and host.requests.size() == 2 and entry._check != null and fake.nets.size() == 1,
			"back: the attempt starts again by itself (%s): %d requests" % [next, host.requests.size()])
		# The request from before the background ends late, either way.
		host.answer(offer() if next == "another cause" else {"error": "refused", "status": 503}, 0)
		check(help.visible and code() == "other_network" and not still().is_empty() and entry._host == host
			and entry._check != null and not entry._selection.visible,
			"its reply changes nothing (%s): '%s'" % [next, code()])
		at(1000, 200000)
		check(fake.nets.size() == 2 and not fake.nets[1].cancelled, "with a check of its own (%s)" % next)
		(help.get_node("%Details") as Button).pressed.emit()
		match next:
			"success":
				host.answer(offer())
				check(not help.visible and entry._selection.visible and entry._host == host
					and entry._check == null, "success after the return goes on")
			"the same cause", "the same cause, in a subnet":
				# Inside a subnet of this device the word comes at 6 s, not at 3 s.
				var when := 3000 if next == "the same cause" else 6000
				fake.nets[1].reply = elsewhere() if when == 3000 \
					else elsewhere("192.168.1.154", "wifi", false, "192.168.1.9")
				at(when, 200000)
				check(help.visible and code() == "other_network" and not still().is_empty() and retry.has_focus()
					and (help.get_node("%Evidence") as Control).visible and cause().is_empty(),
					"%s: the view stays as it is: '%s' '%s'" % [next, code(), cause()])
				host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
				check(help.visible and code() == "other_network" and still().is_empty() and retry.has_focus()
					and (help.get_node("%Evidence") as Control).visible and entry._host == null,
					"%s: and after the failure: '%s' '%s'" % [next, code(), still()])
			"another cause":
				fake.nets[1].reply = verdict("blocked", false)
				at(5999, 200000)
				check(help.visible and not still().is_empty(), "the view waits for the check's word")
				# Only frames move the check from here, as in the app.
				fake.now = 206000
				for i: int in 3:
					await process_frame
				var cancel := entry._connecting.get_node("%Cancel") as Button
				check(not help.visible and entry._connecting.visible and entry._host == host and cancel.has_focus()
					and cause() == "Still trying. The computer may be blocking this device.",
					"another cause shows the connecting view with its line: '%s' %s" % [cause(), help.visible])
				host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
				check(help.visible and code() == "blocked" and still().is_empty() and entry._host == null
					and not entry._connecting.visible, "and its failure opens the view: '%s'" % code())
		finish()

	var page := FakeWifi.new()
	open_running(LOCAL, page)
	await settle()
	var help := entry._help
	var shown := help.visible
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	var action := help.get_node("%Action") as Button
	action.grab_focus()
	action.pressed.emit()
	background()
	foreground()
	at(20000, 200000)
	check(shown and help.visible and still().is_empty() and (help.get_node("%Retry") as Button).has_focus()
		and entry._host == null and entry._check == null and host.requests.size() == 1 and fake.nets.size() == 1,
		"after the attempt ended, a return starts nothing: %d requests" % host.requests.size())
	finish()


func check_failures() -> void:
	setup()
	select()
	at(200)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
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
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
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
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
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
		host.answer(attempt[1])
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
		host.answer(attempt[0])
		check(entry._hosts.visible and entry._hosts._status.text == attempt[1] and not entry._help.visible
			and fake.nets[0].cancelled and entry._check == null, "%s keeps its message" % [attempt[0]])
		finish()


## The app leaves the screen, told as the engine tells it.
func background() -> void:
	notification(MainLoop.NOTIFICATION_APPLICATION_FOCUS_OUT)
	notification(MainLoop.NOTIFICATION_APPLICATION_PAUSED)


## And comes back, at 200000 on the fake clock.
func foreground() -> void:
	fake.now = 200000
	notification(MainLoop.NOTIFICATION_APPLICATION_RESUMED)
	notification(MainLoop.NOTIFICATION_APPLICATION_FOCUS_IN)


func check_interruptions() -> void:
	setup()
	select()
	at(1000)
	entry._connecting.cancelled.emit()
	check(entry._hosts.visible and fake.nets[0].cancelled and entry._check == null, "Cancel drops the check")
	fake.nets[0].reply = verdict("blocked", false)
	host.answer({"error": "unavailable"})
	check(entry._hosts.visible and not entry._help.visible, "a cancelled attempt says nothing")
	finish()

	setup()
	select()
	at(1000)
	background()
	check(fake.nets[0].cancelled and entry._check == null, "going to the background drops the check")
	var old := host
	old.answer({"error": "unavailable"})
	check(not entry._help.visible and entry._host == old, "a suspended attempt says nothing")
	foreground()
	at(999, 200000)
	check(fake.nets.size() == 1, "the deadline counts again after resume")
	at(1000, 200000)
	check(fake.nets.size() == 2 and not fake.nets[1].cancelled, "resume checks again")
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	# Only frames move the check from here, as in the app.
	fake.nets[1].reply = verdict("reachable")
	for i: int in 3:
		await process_frame
	check(code() == "reachable" and entry._host == null,
		"and a resumed attempt that fails says why: '%s'" % code())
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
	first.answer({"error": "unavailable"})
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
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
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


## A loopback host that announces itself to the entry's listener. True once it is heard.
func announce(sender: PacketPeerUDP, port: int, host_name := "Den") -> bool:
	sender.set_dest_address("127.0.0.1", entry.announcements.local_port())
	sender.put_packet(JSON.stringify({"t": "couchcoop-announce", "v": 1,
		"id": "0123456789abcdef0123456789abcdef", "host": "127.0.0.1", "port": port,
		"name": host_name}).to_utf8_buffer())
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline:
		entry.announcements.poll()
		for heard: Dictionary in entry.announcements.heard():
			if heard.info.port == port:
				return true
		OS.delay_msec(2)
	return false


## The entry owns the listener: it listens from the hosts screen until a session is
## connected, and never in the background.
func check_announcements() -> void:
	var sender := PacketPeerUDP.new()
	check(sender.bind(0, "127.0.0.1") == OK, "bind a loopback host")
	var lock := FakeLock.new()
	setup(lock)
	check(entry.announcements.is_listening() and lock.acquired == 1, "listens on the hosts screen")
	check(announce(sender, 14001) and entry._hosts._nearby_rows.keys() == ["http://127.0.0.1:14001"],
		"the hosts screen lists an announced host: %s" % [entry._hosts._nearby_rows.keys()])

	select()
	await process_frame
	at(1000)
	fake.nets[0].reply = verdict("blocked", false)
	at(6000)
	await process_frame
	check(not entry._hosts.visible and fake.nets[0].cancelled and not cause().is_empty(),
		"the hosts screen is gone and the check has settled")
	check(entry.announcements.is_listening() and announce(sender, 14002) and entry._hosts._nearby_rows.is_empty(),
		"announcements still arrive while the attempt is pending")

	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	await process_frame
	check(entry._help.visible and entry._host == null and entry.announcements.is_listening()
		and announce(sender, 14003), "and while the help view shows")

	entry.return_to_hosts("")
	await process_frame
	check(entry.announcements.is_listening() and lock.acquired == 1 and lock.released == 0,
		"without a gap back to the hosts")

	select()
	entry._submitted()
	await process_frame
	check(not entry.announcements.is_listening() and lock.released == 1, "a connected session stops it")
	entry._drop_attempt()
	await process_frame
	check(entry.announcements.is_listening() and lock.acquired == 2, "a reconnect starts it again")

	background()
	check(not entry.announcements.is_listening() and lock.released == 2, "the background stops it at once")
	await process_frame
	await process_frame
	check(not entry.announcements.is_listening() and lock.acquired == 2, "and keeps it stopped")
	foreground()
	check(entry.announcements.is_listening() and lock.acquired == 3 and announce(sender, 14004),
		"the return starts it for a pending attempt")

	entry._submitted()
	await process_frame
	background()
	foreground()
	await process_frame
	check(not entry.announcements.is_listening() and lock.acquired == 3 and lock.released == 3,
		"and not for a connected session")

	entry.return_to_hosts("")
	answer_held()
	await process_frame
	background()
	check(not entry.announcements.is_listening() and lock.released == 4, "the hosts screen stops in the background")
	foreground()
	check(entry.announcements.is_listening() and lock.acquired == 5, "and listens on return")
	finish()
	check(lock.acquired == 5 and lock.released == 5, "the lock is released with the screen: %d %d"
		% [lock.acquired, lock.released])

	# A saved game that only announces itself at another address, heard before the choice.
	setup()
	entry._hosts.saved_hosts.remember(LOCAL, "Den")
	check(announce(sender, 14005), "an announcement before the choice")
	select()
	at(1000)
	fake.nets[0].reply = verdict("nothing_there", false)
	at(2000)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	check(code() == "moved" and entry._help.report.moved == {"name": "Den", "origin": "http://127.0.0.1:14005",
		"id": "0123456789abcdef0123456789abcdef"}, "the check reads the listener: %s" % [entry._help.report])
	entry._hosts.saved_hosts.forget(LOCAL)
	finish()
	sender.close()


const ID := "0123456789abcdef0123456789abcdef"
const OTHER_ID := "ffffffffffffffffffffffffffffffff"
const MOVED_TO := "http://192.168.1.9:13337"


## A game found by the search, as a reply gives it. An empty `id` is a reply without one.
func game(last: int, host_name := "Den", id := "") -> Dictionary:
	var info := {"name": host_name, "origin": "http://192.168.1.%d:13337" % last}
	if not id.is_empty():
		info.id = id
	return info


## The `moved` of a failed attempt at the saved LOCAL, after the search found `games`. With
## `merged` they are sightings that pass the search's own merge, which reports an origin once.
func moved_after(saved_name: String, saved_id: String, games: Array, merged := false) -> Dictionary:
	setup()
	entry._hosts.saved_hosts.forget(LOCAL)
	entry._hosts.saved_hosts.remember(LOCAL, saved_name, saved_id)
	select()
	at(1000)
	if not fake.discoveries.is_empty():
		for info: Dictionary in games:
			if merged:
				fake.discoveries[0]._saw(info)
			else:
				fake.discoveries[0].host_found.emit(info)
	fake.nets[0].reply = verdict("nothing_there", false)
	at(2000)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	var moved: Dictionary = entry._help.report.get("moved", {}) if code() == "moved" else {}
	entry._hosts.saved_hosts.forget(LOCAL)
	finish()
	return moved


func check_identifiers() -> void:
	var by_id := {"name": "Den", "origin": MOVED_TO, "id": ID}
	var found := moved_after("Den", ID, [game(7, "Den", OTHER_ID)])
	check(found.is_empty(), "the same name with another identifier has not moved: %s" % [found])
	found = moved_after("Den", ID, [game(9, "Study", ID)])
	check(found == {"name": "Den", "origin": MOVED_TO, "id": ID, "otherName": true},
		"the same identifier under another name has: %s" % [found])
	for games: Array in [[game(9, "Den", ID), game(7, "Den", OTHER_ID)],
			[game(7, "Den", OTHER_ID), game(9, "Den", ID)], [game(9, "Den", ID), game(7)],
			[game(7), game(9, "Den", ID)]]:
		found = moved_after("Den", ID, games)
		check(found == by_id, "of two games with one name, the identifier picks: %s" % [found])
	found = moved_after("Den", ID, [game(9)])
	check(found == {"name": "Den", "origin": MOVED_TO}, "a game without an identifier is known by name: %s" % [found])
	found = moved_after("Den", "", [game(9, "Den", OTHER_ID)])
	check(found == {"name": "Den", "origin": MOVED_TO, "id": OTHER_ID},
		"a saved host without one is known by name: %s" % [found])
	found = moved_after("Den", "", [game(9, "Study", ID)])
	check(found.is_empty(), "and only by name: %s" % [found])
	# A host saved by its address alone has no name to compare.
	found = moved_after(LOCAL, ID, [game(9, "Study", ID)])
	check(found == {"name": "", "origin": MOVED_TO, "id": ID, "otherName": true},
		"an unnamed saved host is known by identifier: %s" % [found])
	found = moved_after("Den", ID, [{"name": "Den", "origin": "http://192.168.1.5:13338", "id": ID}])
	check(found.is_empty(), "another port of the same address is not a move: %s" % [found])

	# An identifier counts also when it comes after the first sighting of its origin, and a
	# later sighting without one does not take it away.
	for games: Array in [[game(9), game(9, "Den", OTHER_ID)], [game(9, "Den", OTHER_ID), game(9)]]:
		found = moved_after("Den", ID, games, true)
		check(found.is_empty(), "another identifier, in any order, has not moved: %s" % [found])
	for games: Array in [[game(9, "Study"), game(9, "Study", ID)], [game(9, "Study", ID), game(9, "Study")]]:
		found = moved_after("Den", ID, games, true)
		check(found == {"name": "Den", "origin": MOVED_TO, "id": ID, "otherName": true},
			"the saved identifier, in any order, has: %s" % [found])

	var report := moved_report(MOVED_TO, "Den")
	var same := Help.advice(report) + "\n".join(Help.evidence(report, true))
	report.moved.otherName = true
	var other := Help.advice(report) + "\n".join(Help.evidence(report, true))
	check(same.contains("same name") and not other.contains("same name") and other.contains("192.168.1.9"),
		"a game known by identifier is not said to have the same name: %s" % other)
	check(Help.advice(report).split(" ", false).size() < 30, "and its advice stays under 30 words")


## The identifier that came with an offer is saved with the host, and goes with the move.
func check_saved_identifier() -> void:
	# Announced while the attempt runs.
	var sender := PacketPeerUDP.new()
	check(sender.bind(0, "127.0.0.1") == OK, "bind a loopback host")
	var origin := "http://127.0.0.1:14006"
	setup()
	entry._hosts.saved_hosts.forget(origin)
	select(origin)
	check(announce(sender, 14006), "an announcement during the attempt")
	host.answer(offer())
	check(saved_id(origin) == ID, "an offer saves the announced identifier: '%s'" % saved_id(origin))
	finish()
	sender.close()

	# From a reply, where nothing is announced: it comes with the choice. These addresses are
	# not private ones, so an attempt at them ends at once and sends nothing.
	const CHOSEN := "http://192.0.2.9:13337"
	const ELSEWHERE := "http://192.0.2.10:13337"
	setup()
	entry.announcements.set_listening(false)
	entry.announcements.supported = false
	entry._hosts._discovery._saw({"name": "Den", "origin": CHOSEN, "id": ID})
	entry._hosts._select(CHOSEN, "Den")
	check(entry._host == null and entry._host_ids == {CHOSEN: ID} and entry._hosts.selected_ids.is_empty(),
		"the choice carries the identifier: %s" % entry._host_ids)
	entry._help.report = {"origin": CHOSEN}
	entry._connect_again(CHOSEN, "Den")
	check(entry._host_ids == {CHOSEN: ID}, "Try again keeps it: %s" % entry._host_ids)
	entry._help.report = {"origin": CHOSEN, "moved": {"name": "Den", "origin": ELSEWHERE, "id": OTHER_ID}}
	entry._connect_again(ELSEWHERE, "Den")
	check(entry._host_ids == {ELSEWHERE: OTHER_ID}, "the moved button carries the identifier that was found")
	entry._help.report = {"origin": CHOSEN}
	entry._connect_again(ELSEWHERE, "Den")
	check(entry._host_ids.is_empty(), "and another address carries none: %s" % entry._host_ids)
	finish()

	setup()
	entry._hosts.saved_hosts.forget(LOCAL)
	select()
	entry._host_ids = {LOCAL: ID}
	host.answer(offer())
	check(saved_id(LOCAL) == ID, "an offer saves the identifier of the choice: '%s'" % saved_id(LOCAL))
	finish()
	for saved: String in [origin, LOCAL]:
		setup()
		entry._hosts.saved_hosts.forget(saved)
		finish()


## The identifier that only the check's own search heard is saved too, whether the offer
## comes before the probes settle or after.
func check_searched_identifier() -> void:
	for settled: bool in [false, true]:
		setup()
		entry._hosts.saved_hosts.forget(LOCAL)
		entry._hosts.saved_hosts.remember(LOCAL, "Den")
		select()
		at(1000)
		fake.discoveries[0]._saw(game(5, "Den", ID))
		if settled:
			fake.nets[0].reply = verdict("reachable")
			at(2000)
		host.answer(offer())
		check(saved_id(LOCAL) == ID, "the search's identifier is saved, settled %s: '%s'"
			% [settled, saved_id(LOCAL)])
		entry._hosts.saved_hosts.forget(LOCAL)
		finish()


## The hosts screen's choice makes a host of its own, which has asked nothing while the
## addresses are raced. This puts a held one in its place.
func hold_raced() -> void:
	host = Held.new(entry._host.origin)
	hosts.append(host)
	entry.add_child(host)
	entry._host = host


## Of a link's addresses, the winner is saved with its own identifier or with none, never
## with the one of the address in front.
func check_listed_identifier() -> void:
	const FRONT := "http://127.0.0.1:1"
	const WINNER := "http://127.0.0.1:2"
	const KEPT := "11111111111111111111111111111111"
	for known: String in [ID, ""]:
		for again: bool in [false, true]:
			setup()
			forget_all()
			entry._hosts.saved_hosts.remember(WINNER, "Den", KEPT)
			entry._hosts._discovery._saw({"name": "Other", "origin": FRONT, "id": OTHER_ID})
			if not known.is_empty():
				entry._hosts._discovery._saw({"name": "Den", "origin": WINNER, "id": known})
			var others: Array[String] = [WINNER]
			entry._hosts._select(FRONT, "Den", others)
			hold_raced()
			connects(1)
			at(301, fake.now)
			if again:
				at(1000, fake.now)
				fake.nets.back().reply = verdict("reachable")
				host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
				await settle()
				(entry._help.get_node("%Retry") as Button).pressed.emit()
				hold_raced()
				connects(3)
				at(301, fake.now)
			check(asked() == [WINNER], "the second address wins: %s" % [asked()])
			host.answer(offer())
			var expected := KEPT if known.is_empty() else known
			check(saved_id(WINNER) == expected, "it is saved with its own identifier, known '%s', again %s: '%s'"
				% [known, again, saved_id(WINNER)])
			forget_all()
			finish()


func saved_id(origin: String) -> String:
	for saved: Dictionary in entry._hosts.saved_hosts.list():
		if saved.origin == origin:
			return saved.get("id", "")
	return ""


func check_names() -> void:
	setup()
	select(NAMED)
	at(100)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_RESOLVE})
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
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	check(code() == "unknown" and not entry._help.report.has("port"),
		"the unencrypted port is no port for HTTPS: %s" % entry._help.report)
	finish()

	for variant: Array in [[NAMED, ["192.168.1.5", "192.168.1.6"]], [NAMED, ["fd00::5"]], ["https://[fd00::5]:443", []]]:
		setup()
		select(variant[0])
		fake.addresses = variant[1]
		fake.status = IP.RESOLVER_STATUS_DONE
		at(1000)
		host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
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


## The engine still writes to a lookup that is waiting, so its slot is not freed and
## its answer is not another name's.
func check_abandoned_lookups() -> void:
	for ended: IP.ResolverStatus in [IP.RESOLVER_STATUS_DONE, IP.RESOLVER_STATUS_ERROR]:
		for deadline: bool in [false, true]:
			var label := "%s, %d" % ["deadline" if deadline else "cancel", ended]
			setup()
			select(NAMED)
			at(1000)
			if deadline:
				at(6000)
				check(not cause().is_empty(), "the deadline has passed (%s)" % label)
			entry.return_to_hosts("")
			check(fake.names.size() == 1 and fake.erased.is_empty(), "a waiting lookup is not erased (%s): %s"
				% [label, fake.erased])
			fake.now = 200000
			select(NAMED)
			at(1000, 200000)
			check(fake.erased.is_empty(), "nor by a later check while it waits (%s): %s" % [label, fake.erased])
			entry.return_to_hosts("")
			fake.statuses[7] = ended
			fake.addresses = ["192.168.1.5"]
			fake.now = 300000
			select(NAMED)
			at(1000, 300000)
			check(fake.erased == [7] and fake.nets.is_empty(), "a later check frees it and leaves its answer (%s): %s, %d"
				% [label, fake.erased, fake.nets.size()])
			# Its own lookup, once done, is erased at once.
			fake.statuses[9] = IP.RESOLVER_STATUS_DONE
			at(1100, 300000)
			check(fake.erased == [7, 9] and fake.nets.size() == 1, "a finished lookup is erased at once (%s): %s"
				% [label, fake.erased])
			entry.return_to_hosts("")
			fake.now = 400000
			select(NAMED)
			at(1000, 400000)
			check(fake.erased.count(7) == 1, "and only once (%s): %s" % [label, fake.erased])
			finish()


## A reply that has arrived is read when the probes finish before the search reads it.
func check_queued_reply() -> void:
	for cancelled: bool in [false, true]:
		setup()
		entry._hosts.saved_hosts.remember(LOCAL, "Den")
		select()
		at(100)
		var said: Array = []
		if cancelled:
			at(1000)
			entry._check.interim.connect(func(of: Dictionary) -> void: said.append(of.code))
			entry._check.finished.connect(func(of: Dictionary) -> void: said.append(of.code))
		else:
			host.answer({"error": "invalid_offer", "isOffer": false})
		var search := fake.discoveries[0]
		search.host_found.connect(func(info: Dictionary) -> void: said.append(info.origin))
		var sender := PacketPeerUDP.new()
		sender.set_dest_address("127.0.0.1", search._socket.get_local_port())
		sender.put_packet(JSON.stringify({"t": "couchcoop-host", "v": 1, "host": "192.168.1.9", "port": 13337,
			"url": null, "name": "Den"}).to_utf8_buffer())
		OS.delay_msec(50)
		fake.nets[0].reply = verdict("reachable")
		if cancelled:
			var running := entry._check
			running.cancel()
			running.tick()
			check(said.is_empty(), "cancel reads no reply and says nothing: %s" % [said])
		else:
			at(200)
			check(code() == "moved" and said == ["http://192.168.1.9:13337"],
				"a queued reply in the tick that ends the probes: '%s' %s" % [code(), said])
		sender.close()
		finish()


## A game on loopback that announces itself to the entry's listener, and receives what the
## client tells it.
class Game:
	var socket := PacketPeerUDP.new()
	var port: int
	var origin: String

	func _init(of_port: int) -> void:
		port = of_port
		origin = "http://127.0.0.1:%d" % port
		socket.bind(0, "127.0.0.1")

	## `{"text", "from"}` for each datagram that has arrived, `from` being its source port.
	func received() -> Array[Dictionary]:
		OS.delay_msec(10)
		var messages: Array[Dictionary] = []
		while socket.get_available_packet_count() > 0:
			var text := socket.get_packet().get_string_from_utf8()
			messages.append({"text": text, "from": socket.get_packet_port()})
		return messages


func message(game_port: int, result: String, from: int) -> Dictionary:
	return {"text": '{"t":"couchcoop-trouble","v":1,"id":"%s","port":%d,"code":"%s"}' % [ID, game_port, result],
		"from": from}


func frames() -> void:
	for i: int in 2:
		await process_frame


## A probe reply with this TCP result, and the verdict that goes with it.
func probe_found(result: String, value := "unknown") -> Dictionary:
	return verdict(value, false, {"facts": {"tcp": {"result": result}}})


## The messages `game` gets while the clock runs on for `ms`, in steps of 250.
func listen_for(game: Game, ms := 5000) -> Array[Dictionary]:
	var messages := game.received()
	for step: int in ceili(ms / 250.0):
		fake.now += 250
		await frames()
		messages.append_array(game.received())
	return messages


## Back to the hosts, with the request answered before frames free its host.
func leave() -> void:
	entry.return_to_hosts("")
	answer_held()


## A new screen with an attempt at `game`, which has announced itself unless told not to,
## and whose check is probing. Returns the port that the listener has.
func attempt_at(game: Game, announced := true) -> int:
	setup()
	entry._hosts.saved_hosts.forget(game.origin)
	if announced:
		check(announce(game.socket, game.port), "%d announces itself" % game.port)
	var from := entry.announcements.local_port()
	select(game.origin)
	at(1000)
	return from


## The last net finds `result`, and the check reads it.
func finds(result: String, value := "unknown") -> void:
	fake.nets.back().reply = probe_found(result, value)
	entry._check.tick()


func check_trouble_evidence() -> void:
	var game := Game.new(14101)
	for result: String in ["timeout", "refused"]:
		var from := attempt_at(game)
		check(game.received().is_empty(), "nothing before there is evidence")
		finds(result)
		var first := game.received()
		check(first == [message(game.port, result, from)] and from > 0,
			"a probe %s is told at once, from the listening port: %s" % [result, first])
		fake.now += 999
		await frames()
		check(game.received().is_empty(), "no second message within 1 s")
		fake.now += 1
		await frames()
		check(game.received() == [message(game.port, result, from)], "the second after 1 s")
		var rest := await listen_for(game)
		check(rest == [message(game.port, result, from)] and entry._reports.is_empty(),
			"and a third, and no more (%s): %s" % [result, rest])
		finish()

	for result: String in ["ok", "unreachable", "net_unreachable", "denied", "error"]:
		attempt_at(game)
		finds(result)
		var said := await listen_for(game)
		check(said.is_empty(), "a probe %s is not told: %s" % [result, said])
		finish()

	attempt_at(game)
	at(6000)
	var said := await listen_for(game)
	check(said.is_empty(), "nor a probe with no result by the deadline: %s" % [said])
	finish()

	# What the request says is no evidence.
	for reply: Dictionary in [{"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT},
			{"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT}]:
		attempt_at(game)
		host.answer(reply)
		finds("ok")
		said = await listen_for(game)
		check(said.is_empty(), "TCP connected and the request %s: %s" % [reply, said])
		finish()

	# An HTTP answer, or a connection that broke, shows a connection, whatever the probe finds.
	for reply: Dictionary in [{"error": "refused", "status": 503}, {"error": "invalid_offer"},
			{"error": "unavailable", "result": HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, "status": 200},
			{"error": "legacy"},
			# A connection that was made and broke before any status.
			{"error": "unavailable", "result": HTTPRequest.RESULT_CONNECTION_ERROR},
			{"error": "unavailable", "result": HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR}]:
		attempt_at(game)
		host.answer(reply)
		if entry._check != null:
			finds("timeout")
		said = await listen_for(game)
		check(said.is_empty(), "an HTTP answer %s before the probe: %s" % [reply, said])
		finish()

		attempt_at(game)
		finds("timeout")
		host.answer(reply)
		said = await listen_for(game)
		check(said.size() == 1, "and after the first message it ends them (%s): %d" % [reply, said.size()])
		finish()

	attempt_at(game)
	host.answer(offer())
	said = await listen_for(game)
	check(said.is_empty(), "success before the evidence: %s" % [said])
	finish()

	attempt_at(game)
	finds("timeout")
	host.answer(offer())
	said = await listen_for(game)
	check(said.size() == 1, "success ends the three: %d" % said.size())
	# The client's own reconnect asks again, and is not the player's attempt.
	entry._fetch(host)
	at(1000, fake.now)
	announce(game.socket, game.port)
	finds("timeout")
	said = await listen_for(game)
	check(fake.nets.size() == 2 and said.is_empty(), "a reconnect tells nothing: %s" % [said])
	finish()

	# A seat that the player chooses is.
	attempt_at(game)
	host.answer(offer())
	entry._way.switch_seat("2")
	var deadline := Time.get_ticks_msec() + 2000
	while host.requests.size() < 2 and Time.get_ticks_msec() < deadline:
		await process_frame
	at(1000, fake.now)
	announce(game.socket, game.port)
	finds("timeout")
	said = await listen_for(game)
	check(said.size() == 3, "a chosen seat that does not connect is told: %d" % said.size())
	finish()


func check_trouble_lifetime() -> void:
	var game := Game.new(14102)
	attempt_at(game)
	leave()
	check(fake.nets[0].cancelled, "the check is cancelled")
	var said := await listen_for(game)
	check(said.is_empty(), "cancelled before the evidence: %s" % [said])
	finish()

	attempt_at(game)
	finds("timeout")
	entry._connecting.cancelled.emit()
	answer_held()
	said = await listen_for(game)
	check(said.size() == 3 and entry._hosts.visible, "cancelled after it: all three: %d" % said.size())
	finish()

	attempt_at(game)
	finds("timeout")
	var listening := entry.announcements.local_port()
	background()
	check(entry._reports.is_empty() and not entry.announcements.is_listening(), "the background ends them")
	foreground()
	at(1000, 200000)
	check(announce(game.socket, game.port), "announced again after the return")
	finds("timeout")
	said = await listen_for(game)
	check(said == [message(game.port, "timeout", listening)],
		"one message before the background, and none after it, once per attempt: %s" % [said])
	finish()

	# Before there was evidence, the attempt still has all three to send after the return.
	attempt_at(game)
	background()
	foreground()
	at(1000, 200000)
	check(announce(game.socket, game.port), "announced after the return")
	finds("timeout")
	said = await listen_for(game)
	check(said.size() == 3, "the restarted check tells it: %d" % said.size())
	finish()

	# A new attempt leaves the three of the one before, and sends its own.
	var other := Game.new(14103)
	attempt_at(game)
	finds("timeout")
	leave()
	select(other.origin)
	at(1000, fake.now)
	said = await listen_for(game)
	check(said.size() == 3, "another attempt does not cut them short: %d" % said.size())
	leave()
	select(game.origin)
	at(1000, fake.now)
	announce(game.socket, game.port)
	finds("timeout")
	said = await listen_for(game)
	check(said.size() == 3, "each attempt sends its own three: %d" % said.size())
	finish()

	# A connection to the address, by a later attempt's probe or offer.
	for way: String in ["probe", "offer"]:
		attempt_at(game)
		finds("refused")
		leave()
		select(game.origin)
		if way == "offer":
			host.answer(offer())
		else:
			at(1000, fake.now)
			finds("ok")
		said = await listen_for(game)
		check(said.size() == 1, "a connection to the address ends them (%s): %d" % [way, said.size()])
		finish()

	# A connection elsewhere does not, and the listener stays until the last one has gone.
	attempt_at(game)
	finds("timeout")
	leave()
	select(other.origin)
	host.answer(offer())
	entry._submitted()
	await frames()
	check(entry.announcements.is_listening(), "listening goes on while a report is being sent")
	said = await listen_for(game)
	check(said.size() == 3, "a connection to another game leaves them: %d" % said.size())
	check(not entry.announcements.is_listening(), "and stops with the last message")
	finish()

	# The host's announcements stop.
	var from := attempt_at(game)
	finds("timeout")
	fake.now += 10000
	await frames()
	check(entry.announcements.heard().is_empty(), "the announcement has expired")
	said = await listen_for(game)
	check(said.size() == 3 and said.all(func(one: Dictionary) -> bool: return one.from == from)
		and entry.announcements._senders.is_empty(), "its sender is kept to the last message: %s" % [said])
	finish()

	# The host announces from another socket, as after a restart.
	var restarted := Game.new(game.port)
	attempt_at(game)
	finds("timeout")
	announce(restarted.socket, restarted.port)
	while not entry.announcements.heard_at("127.0.0.1", game.port) or restarted.socket.get_local_port() \
			!= entry.announcements._senders.values().back().get_packet_port():
		entry.announcements.poll()
	said = await listen_for(restarted)
	check(said.size() == 2 and game.received().size() == 1,
		"the rest go to the last announcement's sender: %d" % said.size())
	finish()

	# Both announcements wait for one reading: the later one is the last.
	var replacement := Game.new(game.port)
	attempt_at(game)
	finds("timeout")
	for sender: Game in [game, replacement]:
		sender.socket.set_dest_address("127.0.0.1", entry.announcements.local_port())
		sender.socket.put_packet(JSON.stringify({"t": "couchcoop-announce", "v": 1, "id": ID, "host": "127.0.0.1",
			"port": sender.port, "name": "Den"}).to_utf8_buffer())
	OS.delay_msec(50)
	entry.announcements.poll()
	said = await listen_for(replacement)
	var before := game.received()
	check(said.size() == 2 and before.size() == 1,
		"queued together, the rest go to the later sender: %d, %d" % [said.size(), before.size()])
	finish()


## The address race makes a TCP connection too, which ends what is still to be said about
## its address, whichever address wins. It sends nothing itself.
func check_trouble_raced() -> void:
	var game := Game.new(14109)
	for case: Array in [["it wins", 1], ["another wins", 1], ["none opens", 3]]:
		attempt_at(game)
		finds("timeout")
		leave()
		select_listed([game.origin, OTHER])
		var since := fake.now
		if case[0] == "it wins":
			connects(0)
			at(10, since)
		elif case[0] == "another wins":
			connects(1)
			at(100, since)
			connects(0)
			at(301, since)
		var said := await listen_for(game)
		check(said.size() == case[1] and asked() == [OTHER if case[0] == "another wins" else game.origin],
			"a raced address that opened (%s): %d messages, asked %s" % [case[0], said.size(), asked()])
		finish()


func check_trouble_announcements() -> void:
	var game := Game.new(14104)
	attempt_at(game, false)
	finds("timeout")
	var said := await listen_for(game)
	check(said.is_empty() and entry._reports.is_empty(), "no announcement, no message: %s" % [said])
	finish()

	# Another port of the address is not the game that was tried.
	var neighbour := Game.new(14105)
	setup()
	check(announce(neighbour.socket, neighbour.port), "a neighbour announces itself")
	select(game.origin)
	at(1000)
	finds("timeout")
	said = await listen_for(neighbour)
	check(said.is_empty(), "an announcement of another port: %s" % [said])
	finish()

	# Ten seconds without one.
	setup()
	check(announce(game.socket, game.port), "announced")
	fake.now += 9000
	select(game.origin)
	at(1000, 109000)
	finds("timeout")
	said = await listen_for(game)
	check(said.is_empty(), "an announcement 10 s old: %s" % [said])
	finish()


## An announcement counts as an answer in the check.
func check_announced_cause() -> void:
	var game := Game.new(14106)
	for case: Array in [["timeout", "unknown", "blocked"], ["timeout", "other_network", "blocked"], ["timeout", "other_port", "blocked"],
			["refused", "other_port", "other_port"],
			["timeout", "blocked", "blocked"], ["timeout", "vpn", "vpn"], ["timeout", "no_network", "no_network"],
			["refused", "not_listening", "not_listening"], ["unreachable", "nothing_there", "nothing_there"]]:
		for announced: bool in [true, false]:
			attempt_at(game, announced)
			finds(case[0], case[1])
			host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
			var expected: String = case[2] if announced else case[1]
			check(code() == expected and (expected != "blocked" or not entry._help.report.certain),
				"%s %s, announced %s: '%s'" % [case[1], case[0], announced, code()])
			finish()

	# It is on this network, so the view does not open early to say otherwise.
	attempt_at(game)
	fake.nets[0].reply = elsewhere("192.168.1.154", "wifi", false, "127.0.0.1")
	at(3000)
	check(not entry._help.visible, "an announced game is not said to be elsewhere at 3 s")
	at(6000)
	check(cause() == "Still trying. The computer may be blocking this device.", "it may block: '%s'" % cause())
	finish()


## The choice itself, and Try again, each begin an attempt that may tell its host. The
## request is a real one, to a port where nothing listens.
func check_trouble_chosen() -> void:
	var game := Game.new(14108)
	setup()
	entry._hosts.saved_hosts.forget(game.origin)
	check(announce(game.socket, game.port), "announced before the choice")
	entry._connect_host(game.origin, "Den")
	for turn: String in ["the choice", "Try again"]:
		var deadline := Time.get_ticks_msec() + 5000
		while entry._check != null and not entry._check.has_failed() and Time.get_ticks_msec() < deadline:
			await process_frame
		check(entry._check != null and entry._check.has_failed(), "the request has failed (%s)" % turn)
		at(1000, fake.now - 1000)
		announce(game.socket, game.port)
		finds("refused")
		var said := await listen_for(game)
		check(said.size() == 3, "%s is told of three times: %d" % [turn, said.size()])
		if turn == "the choice":
			entry._connect_again(game.origin, "Den")
	finish()


## A whole check to its timeout, with the game announcing itself every 2 s and the view
## dismissed as soon as it shows.
func check_trouble_timed() -> void:
	var game := Game.new(14107)
	setup()
	entry._hosts.saved_hosts.forget(game.origin)
	var from := 0
	var sent_at: Array[int] = []
	var messages: Array[Dictionary] = []
	var dismissed := false
	for elapsed: int in range(0, 20001, 250):
		fake.now = 100000 + elapsed
		if elapsed % 2000 == 0:
			check(announce(game.socket, game.port), "announces at %d" % elapsed)
		if elapsed == 0:
			from = entry.announcements.local_port()
			select(game.origin)
		# The probe gives up, and the request with it.
		if elapsed == 5500:
			fake.nets[0].reply = probe_found("timeout")
			host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
		await frames()
		if entry._help.visible and not dismissed:
			dismissed = true
			check(code() == "blocked" and elapsed == 5500, "the view shows: '%s' at %d" % [code(), elapsed])
			entry.return_to_hosts("")
		for one: Dictionary in game.received():
			sent_at.append(elapsed)
			messages.append(one)
	var expected := message(game.port, "timeout", from)
	check(dismissed and messages == [expected, expected, expected] and sent_at == [5500, 6500, 7500],
		"exactly three messages, 1 s apart: %s at %s" % [messages, sent_at])
	finish()


func check_wording() -> void:
	var titles := {}
	var texts := {}
	var jargon := RegEx.create_from_string("(?i)\\bport\\b|certificate|hosting|local network")
	for value: String in Help.CODES:
		var report := {"code": value, "certain": value in ["no_network", "not_listening", "other_port",
			"os_denied", "game_refused", "not_a_host", "name_not_found", "reachable"], "origin": LOCAL, "attempt": {},
			"port": 13338, "moved": {"name": "Den", "origin": "http://192.168.1.9:13337"},
			"check": {"facts": {"source": "192.168.0.23", "host": "192.168.1.5"}}}
		titles[Help.title(report)] = value
		texts[Help.advice(report)] = value
		var said := "%s %s" % [Help.title(report), Help.advice(report)]
		var words := Help.advice(report).split(" ", false).size()
		check(words <= 45 if value == "other_network" else words < 30, "%s is short: %d" % [value, words])
		check(report.certain or " may " in said or " probably " in said, "%s is not stated as fact: %s" % [value, said])
		check(jargon.search(said) == null, "%s has no jargon: %s" % [value, said])
		check(Help.addresses(report) == ("This device: 192.168.0.23\nGame: 192.168.1.9" if value == "moved" else ""),
			"%s addresses: '%s'" % [value, Help.addresses(report)])
		check(Help.compared(report) == ({"device": "192.168.0.23", "game": "192.168.1.5", "part": 2}
			if value == "other_network" else {}), "%s compares: %s" % [value, Help.compared(report)])
		if value in ["moved", "other_network"]:
			check("192.168.0.23" not in Help.advice(report), "%s keeps the addresses out of the paragraph" % value)
			report.check = {}
			check(Help.addresses(report).is_empty() and Help.compared(report).is_empty(),
				"%s compares only two known addresses" % value)
	check(Help.title({"code": "game_refused"}) == "The game did not let this device in"
		and Help.advice({"code": "game_refused"}) == "Restart the game on its computer, then try again. It answered with an error.",
		"game_refused is worded")
	check(titles.size() == Help.CODES.size() and texts.size() == Help.CODES.size(),
		"every code has its own title and text: %d, %d" % [titles.size(), texts.size()])
	var general := Help.advice({"code": "unknown"})
	var silent := {"code": "unknown", "check": {"facts": {"tcp": {"result": "timeout"}}}}
	check(Help.advice(silent) == general, "elsewhere the general advice names no firewall")
	Help.system = "Windows"
	check(Help.advice(silent) == general + " If they do, the firewall on the game's computer may be blocking this device.",
		"on Windows a silent address may be a firewall: %s" % Help.advice(silent))
	check(Help.advice({"code": "unknown"}) == general, "on Windows other failures name no firewall")
	Help.system = OS.get_name()
	check_other_network()
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://verdicts.json"))
	for name: String in vectors:
		check(vectors[name].expected.verdict in Help.CODES, "%s is worded" % vectors[name].expected.verdict)
	# Tailscale hands out these addresses, so a silent one says nothing about Wi-Fi.
	Help.system = "Windows"
	for name: String in vectors:
		if not name.begins_with("a tailscale address"):
			continue
		var of := {"code": vectors[name].expected.verdict, "origin": "http://100.101.102.103:13337",
			"check": {"facts": vectors[name].facts}}
		check(Help.title(of) == "The game may be out of reach" and Help.advice(of)
			== "Check that the game is open on the computer and use the address it shows now.",
			"%s: '%s'" % [name, Help.advice(of)])
	# A check that had no probe knows the address from its origin alone.
	check("Wi-Fi" not in Help.advice({"code": "unknown", "origin": "http://100.64.0.1:13337"})
		and "Wi-Fi" in Help.advice({"code": "unknown", "origin": "http://100.128.0.1:13337"}),
		"only the shared range drops the Wi-Fi advice")
	Help.system = OS.get_name()


## The words and the comparison follow what this device is connected with.
func check_other_network() -> void:
	var of := func(reply: Dictionary) -> Dictionary:
		return {"code": "other_network", "certain": false, "origin": "http://192.168.0.2:13337", "attempt": {},
			"check": reply}
	var wifi: Dictionary = of.call(elsewhere())
	check(Help.title(wifi) == "You’re probably on a different Wi-Fi than the game" and Help.advice(wifi)
		== "This device and the game’s computer must use the same home network. Check which Wi-Fi the computer uses, "
		+ "then join it here. Guest Wi-Fi and mobile data won’t work.", "on Wi-Fi: %s" % Help.advice(wifi))
	check(Help.compared(wifi) == {"device": "192.168.1.154", "game": "192.168.0.2", "part": 2}, "the third number")
	var cable: Dictionary = of.call(elsewhere("192.168.1.154", "ethernet"))
	check(Help.title(cable) == "You're probably on a different network than the game"
		and "by cable" in Help.advice(cable) and Help.advice(cable).split(" ", false).size() <= 45,
		"by cable: %s" % Help.advice(cable))
	var mobile: Dictionary = of.call(elsewhere("10.40.2.9", "mobile"))
	check(Help.advice(mobile).begins_with("This device is using mobile data.")
		and Help.advice(mobile).split(" ", false).size() <= 45 and Help.compared(mobile).part == 0,
		"on mobile data: %s" % Help.advice(mobile))
	# A VPN that carries the route: the Wi-Fi address is the one to compare.
	var tunnel: Dictionary = of.call(elsewhere("192.168.1.154", "wifi", true))
	tunnel.check.facts.source = "10.8.0.2"
	check(Help.compared(tunnel).get("device") == "192.168.1.154", "not the VPN's: %s" % Help.compared(tunnel))
	# A router that offers no route leaves no source.
	var unrouted: Dictionary = of.call(elsewhere())
	unrouted.check.facts.source = null
	check(Help.compared(unrouted).get("device") == "192.168.1.154", "without a route: %s" % Help.compared(unrouted))
	for variant: Array in [["192.168.1.154", "172.16.0.2", 0], ["192.168.1.154", "192.169.1.2", 1],
			["192.168.0.154", "192.168.0.2", -1]]:
		var found: Dictionary = Help.compared(of.call(elsewhere(variant[0], "wifi", false, variant[1])))
		check(found.get("part") == variant[2], "%s and %s differ at %d: %s" % [variant[0], variant[1], variant[2], found])
	check("A VPN is also on." in Help.evidence(tunnel) and "A VPN is also on." not in Help.evidence(wifi),
		"the details mention a VPN that is on")
	# The details and the report name the address that is compared, not the route's.
	var mine := "This device: 192.168.1.154 (Wi-Fi)."
	var bare: Dictionary = of.call(elsewhere("192.168.1.154", "wifi", true))
	bare.check.facts.source = null
	for variant: Array in [[wifi, ""], [bare, ""], [tunnel, "The route uses 10.8.0.2 (VPN)."]]:
		for text: String in ["\n".join(Help.evidence(variant[0])), Help.report_text(variant[0])]:
			check(mine in text and "This device: 10.8.0.2" not in text
				and ("The route uses" not in text if variant[1].is_empty() else variant[1] in text),
				"this device and the route: %s" % text)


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
	entry._help.connect_requested.disconnect(entry._connect_again)
	entry._help.connect_requested.connect(func(origin: String, _name: String) -> void: chosen.append(origin))
	at(1000)
	fake.nets[0].reply = verdict("other_port", true, {"port": 13338, "facts": {"host": "192.168.1.5", "port": 13337,
		"source": "192.168.1.23", "onLink": true, "tcp": {"result": "refused", "ms": 3},
		"interfaces": [{"name": "HomeWifiName", "address": "192.168.1.23", "prefix": 24, "kind": "wifi"}],
		"discovery": [{"host": "192.168.1.5", "port": 13338, "name": "Secret Player", "url": "http://secret"}],
		"ping": {"result": "not_measured", "ms": null}}})
	at(1100)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
	await process_frame
	var help := entry._help
	var action := help.get_node("%Action") as Button
	var details := help.get_node("%Details") as Button
	check(action.visible and action.text == "Connect to 192.168.1.5:13338" and action.has_focus(),
		"the action has the focus: %s" % action.text)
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


## The two addresses stand under each other, the part that differs marked.
func check_compared() -> void:
	setup()
	select()
	at(1000)
	fake.nets[0].reply = elsewhere()
	at(1100)
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	await settle()
	var help := entry._help
	var block := help.get_node("%Compare") as Control
	var mine := help.get_node("%Device") as RichTextLabel
	var theirs := help.get_node("%Game") as RichTextLabel
	var same := help.get_node("%Same") as Label
	var advice := help.get_node("%Advice") as Label
	var warn := help.get_theme_color("warn", "Couch").to_html(false)
	check(block.visible and mine.get_parsed_text() == "192.168.1.154" and theirs.get_parsed_text() == "192.168.0.2",
		"both addresses: '%s' '%s'" % [mine.get_parsed_text(), theirs.get_parsed_text()])
	check(mine.text == "192.168.[color=#%s][b]1[/b][/color].154" % warn
		and theirs.text == "192.168.[color=#%s][b]0[/b][/color].2" % warn, "the third number is marked: %s" % theirs.text)
	check(mine.accessibility_name == "This device 192.168.1.154. The third number differs."
		and theirs.accessibility_name == "Game 192.168.0.2. The third number differs."
		and same.visible and same.text == "These should start the same.", "said without colour: %s" % theirs.accessibility_name)
	check(is_equal_approx(mine.global_position.x, theirs.global_position.x)
		and theirs.global_position.y >= mine.get_global_rect().end.y
		and block.global_position.y >= advice.get_global_rect().end.y
		and mine.size.y < 2 * advice.get_line_height(),
		"aligned under the paragraph, one line each: %s %s" % [mine.get_global_rect(), theirs.get_global_rect()])
	check(not (help.get_node("%Addresses") as Control).visible, "the plain lines are not repeated")
	# No Wi-Fi page to open here, so trying again comes first.
	check(not (help.get_node("%Action") as Control).visible and (help.get_node("%Retry") as Button).has_focus(),
		"no main button off Android")
	help.present({"code": "blocked", "certain": false, "origin": LOCAL, "check": {}, "attempt": {}}, "Den")
	check(not block.visible, "other causes compare nothing")
	finish()


## Where the system has a page for it, the main button leads to the Wi-Fi choice.
func check_wifi_page() -> void:
	setup()
	entry._hosts.dismiss()
	var help := entry._help
	var page := FakeWifi.new()
	help.wifi = page
	var chosen: Array[String] = []
	help.connect_requested.disconnect(entry._connect_again)
	help.connect_requested.connect(func(origin: String, _name: String) -> void: chosen.append(origin))
	var report := {"code": "other_network", "certain": false, "origin": LOCAL, "check": elsewhere(), "attempt": {}}
	help.present(report, "Den")
	# A phone held sideways is the short case: the whole screen is in view there.
	for window: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = window
		await settle()
		var bar := (help.get_node("%Scroll") as ScrollContainer).get_v_scroll_bar()
		check(not bar.visible and in_view(help.get_node("%Title") as Control)
			and in_view(help.get_node("%Details") as Control),
			"nothing to scroll at %s: %d in %d" % [window, bar.max_value, bar.page])
	root.size = Vector2i(1280, 720)
	await settle()
	var action := help.get_node("%Action") as Button
	var retry := help.get_node("%Retry") as Button
	check(action.visible and action.text == "Open Wi-Fi settings" and action.has_focus()
		and action.get_global_rect().end.y <= retry.get_global_rect().position.y, "the Wi-Fi button comes first: %s" % action.text)
	for what: int in [Node.NOTIFICATION_APPLICATION_RESUMED, Node.NOTIFICATION_APPLICATION_FOCUS_IN]:
		action.grab_focus()
		help.notification(what)
		check(action.has_focus(), "a return from elsewhere moves nothing")
		action.pressed.emit()
		help.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
		help.notification(what)
		check(retry.has_focus() and chosen.is_empty() and help.visible,
			"back from the page: Try again has the focus and waits (%d, %s)" % [what, chosen])
	check(page.opened == 2, "each press opens the page once: %d" % page.opened)
	report.code = "blocked"
	help.present(report, "Den")
	check(not action.visible, "other causes open no page")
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
	check(code() == "not_listening" and entry._help.get_node("%Title").text == "The game is not waiting for players",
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
		help.connect_requested.disconnect(entry._connect_again)
		help.connect_requested.connect(func(origin: String, _name: String) -> void: chosen.append(origin))
		# Large enough to push the button below the fold of a wide screen.
		enlarge()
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
		entry._help.connect_requested.disconnect(entry._connect_again)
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
		host.answer({"error": "refused", "status": attempt[1]})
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


## What a chosen link with a list does, with an attempt the test holds.
func select_listed(origins: Array[String] = [LOCAL, OTHER, THIRD]) -> void:
	entry._candidates = origins
	entry._settled = false
	select(origins[0], origins[0])


func connects(index: int) -> void:
	fake.probes[index].state = StreamPeerTCP.STATUS_CONNECTED


func refuses(index: int) -> void:
	fake.probes[index].state = StreamPeerTCP.STATUS_ERROR


func dialled() -> Array:
	return fake.probes.map(func(probe: FakeProbe) -> String: return probe.address)


func all_closed() -> bool:
	return fake.probes.all(func(probe: FakeProbe) -> bool: return probe.closed)


## The addresses that the held attempt has asked for an offer.
func asked() -> Array:
	return host.requests.map(func(request: Held.Request) -> String: return request.origin)


func saved() -> Array:
	return entry._hosts.saved_hosts.list().map(func(entry_of: Dictionary) -> String: return entry_of.origin)


func forget_all() -> void:
	for origin: String in saved():
		entry._hosts.saved_hosts.forget(origin)


func check_race() -> void:
	setup()
	select()
	check(fake.probes.is_empty() and asked() == [LOCAL], "a host without a list is asked at once")
	finish()

	setup()
	select_listed()
	check(dialled() == ["192.168.1.5:13337", "10.0.0.3:13337", "10.0.0.4:13337"] and asked().is_empty()
		and entry._connecting.visible and entry._check == null,
		"all are tried at once, before any request: %s %s" % [dialled(), asked()])
	connects(1)
	at(100)
	at(299)
	check(asked().is_empty(), "the first address has 300 ms")
	connects(0)
	at(300)
	check(asked() == [LOCAL] and all_closed() and entry._race == null,
		"and wins when it opens in them: %s" % [asked()])
	finish()

	setup()
	forget_all()
	select_listed()
	connects(2)
	at(100)
	connects(1)
	at(200)
	at(300)
	check(asked().is_empty(), "nothing yet")
	at(301)
	check(asked() == [THIRD] and host.origin == THIRD and all_closed(),
		"after 300 ms the first to open wins: %s" % [asked()])
	check((entry._connecting.get_node("%Message") as Label).text == "Connecting to %s…" % THIRD,
		"the attempt is named by it: %s" % (entry._connecting.get_node("%Message") as Label).text)
	host.answer(offer())
	check(saved() == [THIRD], "and only it is saved: %s" % [saved()])
	entry._fetch(host)
	check(asked() == [THIRD, THIRD] and fake.probes.size() == 3,
		"a reconnect goes to it alone: %s" % [asked()])
	forget_all()
	finish()

	setup()
	select_listed()
	refuses(0)
	at(10)
	check(asked().is_empty(), "with the first refused, the race goes on")
	connects(1)
	at(50)
	check(asked() == [OTHER], "and the next to open wins at once: %s" % [asked()])
	finish()

	setup()
	select_listed()
	for index in 3:
		refuses(index)
	at(10)
	check(asked() == [LOCAL] and fake.nets.is_empty(), "all refused: the first is asked: %s" % [asked()])
	at(999)
	check(fake.nets.is_empty(), "with its check")
	at(1000)
	check(fake.nets.size() == 1 and fake.nets[0].request.host == "192.168.1.5", "as for any host")
	finish()

	setup()
	select_listed()
	at(1999)
	check(asked().is_empty() and fake.nets.is_empty(), "the race may take 2 s")
	at(2000)
	check(asked() == [LOCAL] and all_closed(), "none open: the first is asked: %s" % [asked()])
	check(fake.nets.size() == 1 and fake.nets[0].request.timeoutMs == 3900.0,
		"the check counts from the selection: %s" % [fake.nets.map(func(n: FakeNet) -> Dictionary: return n.request)])
	fake.nets[0].reply = verdict("blocked", false)
	at(5999)
	check(cause().is_empty(), "no cause before 6 s")
	at(6000)
	check(not cause().is_empty(), "a cause at 6 s from the selection")
	finish()


func check_race_left() -> void:
	for way: String in ["Cancel", "Back"]:
		setup()
		select_listed()
		# The host is freed with the attempt; what it was asked stays readable.
		var requests := host.requests
		at(100)
		if way == "Cancel":
			(entry._connecting.get_node("%Cancel") as Button).pressed.emit()
		else:
			entry.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
		check(entry._hosts.visible and entry._host == null and entry._race == null and all_closed(),
			"%s ends the race" % way)
		for index in 3:
			connects(index)
		at(3000)
		await process_frame
		check(requests.is_empty() and fake.nets.is_empty(), "and nothing is requested (%s)" % way)
		finish()

	setup()
	select_listed()
	at(100)
	background()
	check(entry._race == null and all_closed() and asked().is_empty(), "going to the background ends the race")
	connects(0)
	at(3000)
	await process_frame
	check(asked().is_empty(), "with no request while away")
	foreground()
	check(fake.probes.size() == 6 and entry._race != null and asked().is_empty()
		and entry._connecting.visible, "the return races the list again: %s" % [dialled()])
	connects(4)
	at(301, 200000)
	check(asked() == [OTHER], "for one request: %s" % [asked()])
	finish()

	setup()
	select_listed()
	connects(1)
	at(301)
	background()
	foreground()
	# The first address can connect now, to any race that would start again.
	for probe: FakeProbe in fake.probes.slice(3):
		probe.state = StreamPeerTCP.STATUS_CONNECTED
	at(301, 200000)
	check(fake.probes.size() == 3 and entry._race == null and asked() == [OTHER, OTHER],
		"a return during the request asks the same address: %s %s" % [dialled(), asked()])
	finish()


func check_race_again() -> void:
	setup()
	select_listed()
	connects(1)
	at(301)
	at(1000)
	fake.nets[0].reply = verdict("reachable")
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	await settle()
	check(entry._help.visible and entry._help.report.origin == OTHER and entry._host == null,
		"a failed attempt is explained for the address asked")
	(entry._help.get_node("%Retry") as Button).pressed.emit()
	check(entry._host != null and entry._host.origin == LOCAL and entry._race != null and fake.probes.size() == 6
		and dialled().slice(3) == dialled().slice(0, 3), "Try again races the same list: %s" % [dialled()])
	entry.return_to_hosts("")
	# The view's other action names one address.
	entry._help.report = {"origin": OTHER}
	entry._help.connect_requested.emit("http://127.0.0.1:1", "Den")
	check(entry._candidates.is_empty() and entry._race == null and fake.probes.size() == 6,
		"another address is asked alone")
	await request_end()
	finish()

	# Loopback ports with no listener: the request after Try again is real, and refused.
	setup()
	forget_all()
	var origins: Array[String] = ["http://127.0.0.2:1", "http://127.0.0.1:1"]
	select_listed(origins)
	connects(1)
	at(301)
	host.answer(offer())
	entry._fetch(host)
	at(1301)
	fake.nets[0].reply = verdict("reachable")
	host.answer({"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT})
	await settle()
	check(entry._help.visible and entry._help.report.origin == origins[1] and entry._host == null,
		"a failed reconnect is explained for the address that gave the offer")
	(entry._help.get_node("%Retry") as Button).pressed.emit()
	check(entry._race == null and fake.probes.size() == 2 and entry._host != null
		and entry._host.origin == origins[1], "and Try again asks it alone: %s" % [dialled()])
	await request_end()
	forget_all()
	finish()


## A real request has to end before the screen goes, or its coroutine is left waiting.
func request_end() -> void:
	var deadline := Time.get_ticks_msec() + 5000
	var ms := 1100
	while entry._host != null and Time.get_ticks_msec() < deadline:
		await process_frame
		ms += 100
		if not fake.nets.is_empty():
			fake.nets.back().reply = verdict("reachable")
		at(ms, fake.now - ms + 100)


## A pasted link whose address in front HTTP does not allow, with a listener on it.
func check_race_refused_front() -> void:
	var front := TCPServer.new()
	front.listen(0, "127.0.0.2")
	var port := front.get_local_port()
	var listed := TCPServer.new()
	listed.listen(port, "127.0.0.1")
	setup()
	(entry._hosts.get_node("%Address") as LineEdit).text = "http://127.0.0.2:%d/#a=10.0.0.3,127.0.0.1" % port
	(entry._hosts.get_node("%Connect") as Button).pressed.emit()
	check(dialled() == ["10.0.0.3:%d" % port, "127.0.0.1:%d" % port] and entry._host != null
		and entry._host.origin == "http://10.0.0.3:%d" % port, "the list takes its place: %s" % [dialled()])
	connects(1)
	refuses(0)
	at(10)
	var taken: Array[StreamPeerTCP] = []
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if listed.is_connection_available():
			taken.append(listed.take_connection())
			# A moment for any second request.
			deadline = mini(deadline, Time.get_ticks_msec() + 300)
	check(taken.size() == 1 and not front.is_connection_available(),
		"one request, to the winner, and none to the address in front: %d" % taken.size())
	for peer: StreamPeerTCP in taken:
		peer.disconnect_from_host()
	listed.stop()
	front.stop()
	await request_end()
	finish()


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
	await check_wifi_page()
	await check_refused()
	await check_running_view()
	check_running_success()
	await check_running_presses()
	await check_running_failure()
	await check_running_again()
	await check_running_back()
	await check_running_return()
	await check_running_held()
	await check_running_ended()
	await check_running_copy()
	check_offers()
	check_stalled()
	check_early()
	check_failures()
	await check_interruptions()
	check_moved()
	await check_announcements()
	await check_trouble_evidence()
	await check_trouble_lifetime()
	await check_trouble_raced()
	await check_trouble_announcements()
	await check_announced_cause()
	await check_trouble_chosen()
	await check_trouble_timed()
	check_identifiers()
	check_saved_identifier()
	check_searched_identifier()
	await check_listed_identifier()
	check_queued_reply()
	check_names()
	check_abandoned_lookups()
	check_race()
	await check_race_left()
	await check_race_again()
	await check_race_refused_front()
	print("Connection check: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
