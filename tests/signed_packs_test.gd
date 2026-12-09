extends SceneTree

const Manifest = preload("res://shell/packs/manifest.gd")
const PckCheck = preload("res://shell/packs/pck_check.gd")

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	var root: String = OS.get_cmdline_user_args()[0]
	var info: Variant = JSON.parse_string(FileAccess.get_file_as_string(root.path_join("cases.json")))
	for name: String in info["envelopes"]:
		var want: String = info["envelopes"][name]
		var file: String = root.path_join(name + ".json")
		var result: Dictionary = Manifest.verify(FileAccess.get_file_as_bytes(file), 1)
		var got: String = result.get("error", "")
		if want.is_empty():
			_check(name, got.is_empty() and result.get("fingerprint") == info["fingerprint"], str(result))
		else:
			_check(name, got == want, "expected '%s', got '%s'" % [want, got])
	for name: String in info["pcks"]:
		var want: String = info["pcks"][name]
		var file: String = root.path_join("pcks").path_join(name + ".pck")
		var got: String = PckCheck.check(FileAccess.get_file_as_bytes(file), "vector")
		var matched: bool = got.is_empty() if want.is_empty() else got.begins_with(want)
		_check("PCK " + name, matched, "expected '%s', got '%s'" % [want, got])
	print("Godot signed pack cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _check(name: String, passed: bool, detail: String) -> void:
	if passed:
		_passed += 1
		print("PASS  " + name)
	else:
		_failed += 1
		print("FAIL  %s: %s" % [name, detail])
