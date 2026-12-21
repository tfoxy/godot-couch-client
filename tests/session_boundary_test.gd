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


func run() -> void:
	for value: String in ["", "http://host:80", "https://host:0", "https://host:65536",
			"https://host/path", "https://host#x", "https://other@host", "https://host//", "https://host?x"]:
		check(Origin.session_origin(value).is_empty(), value)
	check(Origin.session_origin("https://[::1]/") == "https://[::1]:443", "IPv6 default port")
	var saved := Saved.new(true)
	saved.remember("https://game.example:8443", "Game")
	saved.remember("http://legacy:1234", "Legacy")
	check(Saved.new(true).list().size() == 1 and Saved.new().list().is_empty(), "separate host files")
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
	actual.queue_free()
	var scene: PackedScene = load("res://shell.tscn")
	var entry := scene.instantiate() as Entry
	root.add_child(entry)
	check(entry != null and not entry.has_node("PacksScreen"), "separate layered scene")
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
