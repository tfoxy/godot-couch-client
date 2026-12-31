extends SceneTree

const Shell = preload("res://shell.gd")
const HostOrigin = preload("res://shell/net/host_origin.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	var host: String = "http://console:13337"
	var args: PackedStringArray = PackedStringArray([
		"--connect=" + host, "--pack-base=http://fixtures:8765/", "--host-origin=http://other:12345",
		"--auto-approve-for-test", "--player-name= Offline player ",
	])
	var release: Dictionary = Shell.launch_options(args, false)
	_check(release.origin == host and release.pack_base.is_empty() and not release.auto_approve,
		"release accepts --connect and ignores debug overrides")
	_check(Shell.launch_options(args.slice(1), false).origin.is_empty(),
		"debug flags cannot start a release connection")
	var debug: Dictionary = Shell.launch_options(args.slice(1), true)
	_check(debug.origin == "http://other:12345" and debug.pack_base == "http://fixtures:8765" and debug.auto_approve,
		"debug accepts separate host and pack origins")
	_check(debug.get("player_name") == "Offline player"
		and Shell.launch_options(["--player-name= " + "X".repeat(40) + " "], true).get("player_name") == "X".repeat(32),
		"debug player-name override is trimmed and capped")
	_check(not release.has("player_name"), "release ignores the debug player-name override")
	_check(Shell.fetch_error_text(HTTPRequest.RESULT_TIMEOUT, 0) == "The host did not answer in time.",
		"a fetch timeout reads as plain words")
	_check(Shell.fetch_error_text(HTTPRequest.RESULT_SUCCESS, 404) == "The host answered with an error (HTTP 404)",
		"an HTTP error status reads as plain words")
	_check(Shell.launch_options(args, true).origin == host, "--connect selects the host on a debug relaunch")
	_check(Shell.restart_arguments(
		PackedStringArray(["--rendering-method", "mobile", "--connect=http://first:1234"]),
		PackedStringArray(["--connect=http://old:8765", "--pack-base=http://fixtures:8765", "--connect"]),
		host, false) == PackedStringArray([
			"--rendering-method", "mobile", "--", "--pack-base=http://fixtures:8765", "--connect=" + host,
		]), "restart replaces old --connect arguments and keeps other arguments")
	var headless_restart: PackedStringArray = ["--path", "x", "--headless", "--", "--connect=" + host]
	_check(Shell.restart_arguments(["--path", "x"], [], host, true) == headless_restart,
		"restart restores the headless flag consumed by Godot")
	_check(Shell.restart_arguments(["--path", "x"], [], host, false)
		== PackedStringArray(["--path", "x", "--", "--connect=" + host]),
		"restart preserves a rendered launch without a headless flag")
	_check(Shell.restart_arguments(["--path", "x", "--headless"], [], host, true) == headless_restart,
		"restart keeps an existing headless flag once")

	_check(PlayerSettings.new("").player_name == "Couch player"
		and PlayerSettings.new("GenericDevice").player_name == "Couch player", "generic models use Couch player")
	var player := PlayerSettings.new("  Phone model  ")
	_check(player.player_name == "Phone model" and PlayerSettings.new("X".repeat(40)).player_name.length() == 32,
		"model names are trimmed and capped")
	var value: String = "A".repeat(32)
	_check(player.save_name("  " + value + "extra  ") == OK and player.player_name == value
		and PlayerSettings.new().player_name == value, "saved player names are trimmed, capped and reloaded")
	var file: FileAccess = FileAccess.open(PlayerSettings.PATH, FileAccess.WRITE)
	file.store_string('{"player_name": 5,}')
	file.close()
	_check(PlayerSettings.new("Model").player_name == "Model", "corrupt settings load defaults")
	_check(player.save_name(" New name ") == OK and PlayerSettings.new().player_name == "New name",
		"the next write atomically replaces corrupt settings")

	_check(HostOrigin.from_address(" room.local ") == "http://room.local:13337"
		and HostOrigin.from_address("[2001:db8::1]:13338") == "http://[2001:db8::1]:13338",
		"typed addresses get the default port and accept bracketed IPv6")
	_check(not HostOrigin.from_address("a".repeat(253) + ":65535").is_empty()
		and HostOrigin.from_address("a".repeat(254)).is_empty()
		and HostOrigin.from_address("room:000001").is_empty()
		and HostOrigin.from_address("room:65536").is_empty(), "typed host and port limits are enforced")
	print("Shell option cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _check(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("PASS  " + label)
	else:
		_failed += 1
		print("FAIL  " + label)
