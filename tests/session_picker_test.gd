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
	const PROFILE := '{"schema":1,"settings":[],"presets":[],"actions":[],"seats":[],"gestures":{"peek":true,"drag":true,"scroll":true}}'
	# One fixed memory page and a step function that returns zero.
	const MODULE := "0061736d0100000001060160017f017f03020100050401010101071102066d656d6f72790200047374657000000a0601040041000b"
	var requests: Array[String] = []
	var with_prediction := true
	var requirement := "prediction"
	var missing := ""
	var port: int

	func control_url() -> String:
		return "ws://127.0.0.1:%d" % port

	func _read(kind: String, _limit: int) -> Dictionary:
		requests.append(kind)
		if kind == missing:
			return {"error": "unavailable"}
		if kind == "profile":
			return {"bytes": PROFILE.to_utf8_buffer()}
		var guest := MODULE.hex_decode()
		if kind == "predictor":
			return {"bytes": guest}
		var layers: Array[Dictionary] = [
			{"layer": "C", "features": [{"id": "view", "label": "Live view"}],
				"fallback": "Live view required", "requires": ["stream"]},
			{"layer": "B", "features": [{"id": "controls", "label": "Extra controls"}],
				"fallback": "Live view only", "requires": ["profile", "movement"],
				"schema": 1, "bytes": PROFILE.length(), "sha256": PROFILE.sha256_text()},
		]
		if with_prediction:
			var digest := HashingContext.new()
			digest.start(HashingContext.HASH_SHA256)
			digest.update(guest)
			layers.append({"layer": "A", "features": [{"id": "local", "label": "Local aiming"}],
				"fallback": "Extra controls only", "requires": [requirement],
				"abi": 1, "bytes": guest.size(), "sha256": digest.finish().hex_encode()})
		return {"bytes": JSON.stringify({"sessionVersion": 1, "gameId": "fixture", "streamVersions": [24],
			"autoSeat": true, "hostLobby": false, "layers": layers}).to_utf8_buffer()}


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func setup(with_prediction := true, missing := "", requirement := "prediction") -> void:
	joined.clear()
	entry = Scene.instantiate() as Entry
	root.add_child(entry)
	entry.session_ready.connect(func(_host: Node, offer: Dictionary) -> void:
		joined.append(offer.selected)
		if entry._attempt != null:
			entry._attempt.set_process(false))
	host = FixtureHost.new("https://fixture.example")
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


func run() -> void:
	if listener.listen(0, "127.0.0.1") != OK:
		printerr("FAIL could not start picker fixture listener")
		quit(1)
		return
	OS.unset_environment("COUCHCLIENT_SESSION_A")
	OS.unset_environment("COUCHCLIENT_SESSION_B")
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
