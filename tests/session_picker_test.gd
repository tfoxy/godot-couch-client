extends SceneTree

const Entry = preload("res://shell/session/entry.gd")
const Scene = preload("res://shell/session/entry.tscn")

var passed := 0
var failed := 0
var listener := TCPServer.new()
var entry: Entry
var host: FixtureHost
var joined: Array[String] = []


class FixtureHost extends "res://shell/session/host.gd":
	const PROFILE := '{"schema":1,"settings":[],"presets":[],"actions":[],"seats":[{"id":"02","label":"Second"}],"gestures":{"peek":true,"drag":true,"scroll":true}}'
	# What the query for session minor 1 describes: the seat scope needs the minor.
	const MINOR_PROFILE := '{"schema":1,"settings":[{"key":"freeze","type":"bool","label":"Freeze","default":false,"scope":"seat","group":"readability","applies":"live"}],"presets":[],"actions":[],"seats":[{"id":"02","label":"Second"}],"gestures":{"peek":true,"drag":true,"scroll":true}}'
	# One fixed memory page and a step function that returns zero.
	const MODULE := "0061736d0100000001060160017f017f03020100050401010101071102066d656d6f72790200047374657000000a0601040041000b"
	var requests: Array[String] = []
	var paths: Array[String] = []
	var minor := 0
	var with_prediction := true
	var stream_only := false
	var capabilities: Array
	var maximum: String
	var control_calls := 0
	var requirement := "prediction"
	var missing := ""
	var port: int

	func control_url() -> String:
		control_calls += 1
		return "ws://127.0.0.1:%d" % port

	func start(installed: Array = ["stream"], preference: String = "C", current := Callable()) -> Dictionary:
		capabilities = installed
		maximum = preference
		return await super.start(installed, preference, current)

	func _read(kind: String, _limit: int, query := "") -> Dictionary:
		requests.append(kind)
		paths.append(kind + query)
		if kind == missing:
			return {"error": "unavailable"}
		if kind == "profile":
			return {"bytes": (MINOR_PROFILE if query == "?minor=1" else PROFILE).to_utf8_buffer()}
		var guest := MODULE.hex_decode()
		if kind == "predictor":
			return {"bytes": guest}
		var offered := minor if query == "?minor=1" else 0
		var profile := MINOR_PROFILE if offered > 0 else PROFILE
		var layers: Array[Dictionary] = [
			{"layer": "C", "features": [{"id": "view", "label": "Live view"}],
				"fallback": "Live view required", "requires": ["stream"]},
			{"layer": "B", "features": [{"id": "controls", "label": "Extra controls"}],
				"fallback": "Live view only", "requires": ["profile", "movement"],
				"schema": 1, "bytes": profile.length(), "sha256": profile.sha256_text()},
		]
		if stream_only:
			layers.resize(1)
		elif with_prediction:
			var digest := HashingContext.new()
			digest.start(HashingContext.HASH_SHA256)
			digest.update(guest)
			layers.append({"layer": "A", "features": [{"id": "local", "label": "Local aiming"}],
				"fallback": "Extra controls only", "requires": [requirement],
				"abi": 1, "bytes": guest.size(), "sha256": digest.finish().hex_encode()})
		var offer := {"sessionVersion": 1, "gameId": "fixture", "streamVersions": [24],
			"autoSeat": true, "hostLobby": false, "layers": layers}
		if offered > 0:
			offer.minor = offered
		return {"bytes": JSON.stringify(offer).to_utf8_buffer()}


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func setup(with_prediction := true, missing := "", requirement := "prediction",
		local_layer := "", remembered := "", minor := 0) -> void:
	joined.clear()
	entry = Scene.instantiate() as Entry
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry.session_ready.connect(func(_host: Node, offer: Dictionary) -> void:
		joined.append(offer.selected)
		if entry._attempt != null:
			entry._attempt.set_process(false))
	host = FixtureHost.new("https://fixture.example" if local_layer.is_empty() else "http://192.168.1.5:13337")
	host.stream_only = local_layer == "C"
	host.minor = minor
	entry._preference = remembered
	host.port = listener.get_local_port()
	host.with_prediction = with_prediction
	host.requirement = requirement
	host.missing = missing
	entry.add_child(host)
	entry._host = host
	await entry._fetch(host)


func choose(layer: String) -> void:
	var name: String = {"A": "%JoinPrediction", "B": "%JoinProfile", "C": "%JoinStream"}[layer]
	var button := entry.get_node(name) as Button
	if button.is_visible_in_tree():
		button.pressed.emit()


func expect_join(layer: String, requests: Array[String], label: String) -> void:
	check(joined == [layer], "%s joined %s (got %s)" % [label, layer, joined])
	check(host.requests == requests, "%s requested %s (got %s)" % [label, requests, host.requests])


func reconnect() -> void:
	joined.clear()
	if entry._attempt == null:
		return
	# The stub transport stops before receiver submission.
	entry._playing = true
	entry._retrying = false
	entry._attempt.event({"type": "disconnect"})
	await create_timer(0.6).timeout


func check_local(layer: String, remembered: String = "") -> void:
	# A host can describe prediction with requirements also met by a B client.
	await setup(true, "", "movement", layer, remembered)
	check(host.maximum == "B" and "prediction" not in host.capabilities, "HTTP capped at B without prediction")
	check(host.requests == ["offer"] and joined.is_empty() and host.control_calls == 0,
		"HTTP %s waits for Join" % layer)
	check(entry.get_node("%Layers").visible and not entry.get_node("%JoinPrediction").visible
		and "Local aiming" not in entry.get_node("%List").text, "HTTP hides prediction")
	check(entry.get_node("%JoinProfile").visible == (layer == "B"), "HTTP only shows available layers")
	var warning := entry.get_node_or_null("%LocalWarning") as Label
	check(warning != null and warning.is_visible_in_tree() and "Unencrypted local connection" in warning.text,
		"HTTP warning before Join")
	if entry._attempt == null:
		entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
		entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
		check(host.control_calls == 0 and entry.get_node("%Layers").visible, "resume still waits for Join")
		choose(layer)
		var expected: Array[String] = ["offer", "offer"]
		if layer == "B":
			expected.append("profile")
		expect_join(layer, expected, "HTTP Join")
		await reconnect()
		expected.append("offer")
		if layer == "B":
			expected.append("profile")
		expect_join(layer, expected, "HTTP reconnect")
		check(host.control_calls == 2 and entry._host == host and host.origin == "http://192.168.1.5:13337",
			"HTTP reconnect retains the chosen origin")
		if layer == "B" and remembered.is_empty() and entry._attempt != null:
			joined.clear()
			entry._attempt._next_seat = "02"
			entry._attempt.event({"type": "disconnect"})
			await create_timer(0.6).timeout
			expected.append_array(["offer", "profile"])
			expect_join("B", expected, "HTTP seat change")
			check(entry._host == host and entry._selected_seat == "02", "seat change retains the HTTP host")
			joined.clear()
			entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
			entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
			expected.append_array(["offer", "profile"])
			expect_join("B", expected, "HTTP resume")
			check(entry._host == host and host.origin == "http://192.168.1.5:13337", "resume retains the origin")
	entry.free()


## Both requests ask for minor 1; only a host that offered one is asked for its profile.
func check_minor() -> void:
	for minor: int in [0, 1]:
		await setup(true, "", "prediction", "", "", minor)
		choose("A")
		expect_join("A", ["offer", "profile", "predictor"], "minor %d" % minor)
		var profile := "profile?minor=1" if minor > 0 else "profile"
		check(host.paths == ["offer?minor=1", profile, "predictor"], "minor %d asked %s" % [minor, host.paths])
		var active: Object = entry._attempt.profile if entry._attempt != null else null
		var settings: Array = active.definitions.settings if active != null else []
		check(settings.map(func(item: Dictionary) -> String: return item.scope) == (["seat"] if minor > 0 else []),
			"minor %d profile settings %s" % [minor, settings])
		entry.free()


func run() -> void:
	if listener.listen(0, "127.0.0.1") != OK:
		printerr("FAIL could not start picker fixture listener")
		quit(1)
		return
	OS.unset_environment("COUCHCLIENT_SESSION_A")
	OS.unset_environment("COUCHCLIENT_SESSION_B")
	await check_local("C")
	await check_local("B")
	await check_local("B", "B")
	await check_minor()
	await setup()
	check(entry.get_node("%JoinPrediction").has_focus(), "A has default focus")
	check(host.requests == ["offer"] and joined.is_empty(), "picker fetches only the offer")
	choose("A")
	expect_join("A", ["offer", "profile", "predictor"], "default")
	if entry._attempt != null:
		entry._attempt.event({"type": "fallback", "layer": "B"})
		check(entry._preference == "B" and entry._attempt.profile != null, "runtime A failure keeps B")
		await reconnect()
		expect_join("B", ["offer", "profile", "predictor", "offer", "profile"], "after B downgrade")
	if entry._attempt != null:
		entry._attempt.fallback()
		check(entry._preference == "C" and entry._attempt.profile == null, "runtime B failure removes B")
		await reconnect()
		expect_join("C", ["offer", "profile", "predictor", "offer", "profile", "offer"], "after C downgrade")
	entry.free()

	await setup()
	choose("B")
	expect_join("B", ["offer", "profile"], "explicit B")
	await reconnect()
	expect_join("B", ["offer", "profile", "offer", "profile"], "explicit B reconnect")
	entry.free()

	await setup()
	choose("C")
	expect_join("C", ["offer"], "explicit C")
	await reconnect()
	expect_join("C", ["offer", "offer"], "explicit C reconnect")
	entry.free()

	await setup(false)
	check(entry.get_node("%JoinProfile").has_focus() and not entry.get_node("%JoinPrediction").visible,
		"B-only host focuses B")
	choose("B")
	expect_join("B", ["offer", "profile"], "B-only host")
	host.with_prediction = true
	await reconnect()
	expect_join("B", ["offer", "profile", "offer", "profile"], "new A offer on B reconnect")
	entry.free()

	await setup(true, "predictor")
	choose("A")
	expect_join("B", ["offer", "profile", "predictor"], "failed A")
	await reconnect()
	expect_join("B", ["offer", "profile", "predictor", "offer", "profile"], "failed A reconnect")
	entry.free()

	await setup(true, "profile")
	choose("A")
	expect_join("C", ["offer", "profile"], "failed B dependency")
	await reconnect()
	expect_join("C", ["offer", "profile", "offer"], "failed B reconnect")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_A", "0")
	await setup()
	check(entry.get_node("%JoinProfile").has_focus() and not entry.get_node("%JoinPrediction").visible, "A=0 focuses B")
	choose("B")
	expect_join("B", ["offer", "profile"], "A=0")
	entry.free()

	await setup(true, "", "movement")
	var description: String = entry.get_node("%List").text
	check(entry.get_node("%JoinProfile").has_focus() and not entry.get_node("%JoinPrediction").visible,
		"disabled predictor stays hidden with minimal requirements")
	check("Prediction" not in description and "Local aiming" not in description
		and "Extra controls only" not in description
		and "Extra controls" in description, "only selectable layers are described")
	choose("B")
	expect_join("B", ["offer", "profile"], "A=0 with minimal requirements")
	entry.free()

	OS.set_environment("COUCHCLIENT_SESSION_A", "1")
	OS.set_environment("COUCHCLIENT_SESSION_B", "0")
	await setup()
	expect_join("C", ["offer"], "B=0 disables A")
	check(not entry.get_node("%Layers").visible, "C-only client skips layer picker")
	entry.free()
	listener.stop()
	print("Native session picker: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
