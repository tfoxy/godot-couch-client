extends SceneTree

const Host = preload("res://shell/session/host.gd")
const Origin = preload("res://shell/net/host_origin.gd")
const Saved = preload("res://shell/net/saved_hosts.gd")
const Entry = preload("res://shell/session/entry.gd")

var failed := 0
var passed := 0
var toggles := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		print("FAIL ", label)
		failed += 1


func check_origins() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://origins.json"))
	for vector: Dictionary in vectors.cases:
		var expected: String = vector.origin if vector.origin != null else ""
		if not expected.is_empty() and expected.count(":") == 1:
			expected += ":443" if vector.secure else ":80"
		check(Origin.session_origin(vector.input) == expected, "session origin '%s'" % vector.input)
	print("Origin vectors: ", vectors.cases.size())
	check(Origin.session_origin("http://10.1.2.3") == "http://10.1.2.3:80", "HTTP default port")
	for value: String in ["127.0.0.2", "10.0.0.0.", "10.+1.0.1", "10.0.0.1//", "http://10.0.0.1:"]:
		check(Origin.session_origin(value).is_empty(), value)


func check_links() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://links.json"))
	for vector: Dictionary in vectors.cases:
		var expected: String = vector.origin if vector.origin != null else ""
		if not expected.is_empty() and expected.count(":") == 1:
			expected += ":443" if expected.begins_with("https:") else ":80"
		check(Origin.session_origin(Origin.entered_address(vector.input)) == expected, "entered '%s'" % vector.input)
	print("Link vectors: ", vectors.cases.size())


func has_line(row: Control, text: String) -> bool:
	for label: Label in row.find_children("*", "Label", true, false):
		if label.text == text and label.is_visible_in_tree() and label.get_visible_line_count() > 0:
			return true
	return false


func first_saved(list: VBoxContainer) -> Control:
	return list.find_children("*", "HBoxContainer", false, false)[0] as Control


func check_hosts(entry: Entry, local: String) -> void:
	var screen := entry._hosts
	var discovery := screen._discovery
	var warning := "Unencrypted local connection"
	var before := screen.saved_hosts.list()
	var secure_row := first_saved(screen._saved)
	check(discovery.is_processing() and screen._nearby.is_visible_in_tree(), "layered discovery starts")
	check("Prediction needs HTTPS" in screen._status.text, "transport hint")
	for address: String in ["game.local", "203.0.113.9", "192.168.01.5", "::1", "192.168.1.5"]:
		var reply := JSON.stringify({"t": "couchcoop-host", "v": 1, "host": address, "port": 13337,
			"name": "Nearby", "url": "https://other.example"})
		discovery.host_found.emit(discovery._decode_reply(reply.to_utf8_buffer()))
	await process_frame
	await process_frame
	var origin := "http://192.168.1.5:13337"
	check(screen._nearby_rows.keys() == [origin], "only eligible HTTP advertisements appear")
	check(has_line(screen._nearby_rows[origin], warning), "nearby HTTP warning")
	check(screen.saved_hosts.list() == before and first_saved(screen._saved) == secure_row
		and has_line(secure_row, "Secure") and not has_line(secure_row, warning), "preserve saved HTTPS row")
	discovery.host_lost.emit("http://game.local:13337")
	discovery.host_lost.emit(origin)
	check(screen._nearby_rows.is_empty() and screen.get_node("%NoNearby").visible, "lost and ignored hosts")
	screen._address.text = "game.local:13337"
	screen._connect_address()
	check("https://" in screen._status.text, "refusal explains HTTPS")
	discovery.host_found.emit({"name": "Local", "origin": local})
	check(entry._host == null, "no request before selection")
	var button := screen._nearby_rows[local].get_child(0) as Button
	button.pressed.emit()
	check(not discovery.is_processing() and screen._nearby_rows.is_empty(), "selecting stops discovery")
	var connecting := entry.get_node("%ConnectingWarning") as Label
	check(entry._host.origin == local and connecting.is_visible_in_tree() and connecting.text == warning,
		"selected HTTP host shows connecting warning")
	await entry.get_node("%Layers").visibility_changed
	check(entry._attempt == null, "discovered host waits for Join")
	entry.return_to_hosts("")
	await process_frame
	await process_frame
	check(discovery.is_processing() and has_line(first_saved(screen._saved), warning),
		"return restarts discovery and labels saved HTTP")
	entry._hosts.host_selected.disconnect(entry._connect_host)
	var selected: Array[String] = []
	screen.host_selected.connect(func(value: String, _name: String) -> void: selected.append(value))
	screen._address.text = "192.168.1.5:13337"
	screen._connect_address()
	check(selected == [origin] and screen._address.text == "192.168.1.5:13337", "manual local address")
	screen._address.text = "\u00a0 https://client.example/#host=192.168.1.5 \u00a0"
	screen.get_node("%Connect").pressed.emit()
	check(selected == [origin, origin] and screen._address.text == origin, "pasted link shows its address")
	var refused := "https://client.example/#host=http://203.0.113.9:13337"
	screen._address.text = refused
	screen._status.text = ""
	screen._address.text_submitted.emit(refused)
	check(selected.size() == 2 and screen._address.text == refused and "https://" in screen._status.text,
		"refused link stays in the box")
	screen.layered = false
	screen._address.text = "https://client.example/#host=192.168.1.5"
	screen._connect_address()
	check(selected.size() == 2 and screen._status.text == "Enter a host or host:port.", "legacy address stays strict")
	screen.layered = true


func run() -> void:
	check_origins()
	check_links()
	for value: String in ["", "http://host:80", "https://host:0", "https://host:65536",
			"https://host/path", "https://host#x", "https://other@host", "https://host//", "https://host?x"]:
		check(Origin.session_origin(value).is_empty(), value)
	check(Origin.session_origin("https://[::1]/") == "https://[::1]:443", "IPv6 default port")
	var saved := Saved.new(true)
	saved.remember("https://game.example:8443", "Game")
	saved.remember("http://legacy:1234", "Legacy")
	check(Saved.new(true).list().size() == 1 and Saved.new().list().is_empty(), "separate host files")
	var local := "http://192.168.1.5:13337"
	var secure := "https://192.168.1.5:13337"
	saved.remember(secure, "Secure")
	saved.remember(local, "Local")
	var entries := Saved.new(true).list()
	check(entries.size() == 3 and entries[0].origin == local and entries[1].origin == secure,
		"both transports persist separately")
	saved.forget(local)
	check(Saved.new(true).list()[0].origin == secure, "forgetting HTTP preserves HTTPS")
	var host := Host.new("https://game.example:8443")
	check(host.control_url() == "wss://game.example:8443/client/session/control", "secure control")
	var base := "/render-stream/" + "a".repeat(32)
	var endpoint := host.relay({"url": base + "/ws", "resourceBase": base})
	check(endpoint.get("url") == "wss://game.example:8443" + base + "/ws", "seat relay")
	for path: String in ["//foreign", base + "/..", base + "?x", "https://game.example:9000", base + "/ws/"]:
		check(host.relay({"resourceBase": path, "url": path + "/ws"}).is_empty(), path)
	check(host.relay({"resourceBase": base, "url": "/other/ws"}).is_empty(), "different route")
	var body := "example".to_utf8_buffer()
	check(Host.matches(body, body.size(), "example".sha256_text()), "artifact")
	check(not Host.matches(body, body.size(), "changed".sha256_text()), "stale artifact")
	check(not Host.matches(body, body.size() - 1, "example".sha256_text()), "size mismatch")
	var view := host.create_view()
	check(view.parameters_only and view.reject_resource_redirects, "strict receiver before enter tree")
	view.free()
	host.free()
	host = Host.new(local)
	check(host.control_url() == "ws://192.168.1.5:13337/client/session/control", "local control")
	endpoint = host.relay({"url": base + "/ws", "resourceBase": base})
	check(endpoint.get("url") == "ws://192.168.1.5:13337" + base + "/ws"
		and endpoint.get("resourceBase") == local + base, "local relay and resources")
	for other: String in ["//10.1.2.3", "http://192.168.1.5:9000", "https://192.168.1.5:13337"]:
		check(host.relay({"resourceBase": other + base, "url": other + base + "/ws"}).is_empty(), other)
		check(host.relay({"resourceBase": base, "url": other + base + "/ws"}).is_empty(), "foreign " + other)
	host.free()
	var actual := Host.new(OS.get_cmdline_user_args()[0])
	root.add_child(actual)
	for reason: String in ["legacy", "legacy", "refused", "unavailable", "invalid_offer", "invalid_offer", "unavailable"]:
		var rejected: Dictionary = await actual.start()
		check(rejected.get("error") == reason, "expected %s, got %s" % [reason, rejected])
	var offer: Dictionary = await actual.start()
	check(offer.get("selected") == "C", "C offer over HTTPS")
	var spec := {"bytes": 3, "sha256": "abc".sha256_text()}
	var valid: Dictionary = await actual.artifact("profile", spec)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "verified profile")
	var changed: Dictionary = await actual.artifact("profile", spec)
	check(changed.get("error") == "artifact_mismatch", "changed profile")
	valid = await actual.artifact("profile", spec, 1)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "profile of a minor")
	actual.queue_free()
	actual = Host.new(OS.get_cmdline_user_args()[1])
	root.add_child(actual)
	var redirect: Dictionary = await actual.start()
	check(redirect.get("error") == "unavailable", "local redirect refused")
	offer = await actual.start()
	check(offer.get("selected") == "C", "C offer over HTTP")
	valid = await actual.artifact("profile", spec)
	check(valid.get("bytes") == "abc".to_utf8_buffer(), "local verified profile")
	var predictor: Dictionary = await actual.artifact("predictor", spec)
	check(predictor.has("error"), "local predictor refused without a request")
	actual.queue_free()
	var scene: PackedScene = load("res://shell.tscn")
	var entry := scene.instantiate() as Entry
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	check(entry != null and not entry.has_node("PacksScreen"), "separate layered scene")
	await check_hosts(entry, OS.get_cmdline_user_args()[1])
	entry.fullscreen_requested.connect(func() -> void: toggles += 1)
	entry._playing = true
	var key := InputEventKey.new()
	key.ctrl_pressed = true
	key.alt_pressed = true
	key.shift_pressed = true
	key.pressed = true
	key.keycode = KEY_F
	entry._input(key)
	key.echo = true
	entry._input(key)
	key.pressed = false
	entry._input(key)
	check(toggles == 1 and entry._consumed.is_empty(), "one toggle per desktop shortcut")
	entry.free()
	print("Session boundary: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
