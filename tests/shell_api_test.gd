extends SceneTree

const ShellApi = preload("res://shell/api/shell_api.gd")

var _failures: int = 0


func _initialize() -> void:
	var api: RefCounted = ShellApi.new("test-pack", "http://127.0.0.1:13337", "Test player")
	var config_ok: bool = api.call("config", "COUCHCLIENT_TEST_BOTH", "fallback") == "env"
	config_ok = api.call("config", "COUCHCLIENT_TEST_ARG", "fallback") == "two=2" and config_ok
	config_ok = api.call("config", "COUCHCLIENT_TEST_UNSET", "fallback") == "fallback" and config_ok
	config_ok = api.call("config", "COUCHCLIENT_TEST_UNSET") == "" and config_ok
	_check(config_ok, "config uses environment, the last argument value, then fallback")

	var name: String = "a" + "0".repeat(29) + "-_"
	var expected: String = ProjectSettings.globalize_path("user://pack-data/test-pack").path_join(name)
	var path: String = api.call("data_dir", name)
	var file: FileAccess = FileAccess.open(expected.path_join("probe"), FileAccess.WRITE)
	_check(path == expected and file != null, "data_dir creates a writable directory for a valid name")
	if file != null:
		file.close()
	var invalid: Array[String] = ["", ".", "..", "../escape", "a/b", "a\\b", "A", "-first", name + "x", "a\n"]
	var refused: bool = true
	for entry: String in invalid:
		refused = api.call("data_dir", entry) == "" and refused
	_check(refused, "data_dir refuses invalid names")

	var options: Dictionary = {"WRONG_SETTING": "value"}
	var view: Node = api.call("create_render_stream_view", options)
	_check(view == null, "create_render_stream_view refuses an unrelated option")
	if view != null:
		view.free()
	quit(0 if _failures == 0 else 1)


func _check(ok: bool, label: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + label)
	if not ok:
		_failures += 1
