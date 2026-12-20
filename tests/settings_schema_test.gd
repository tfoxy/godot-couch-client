extends SceneTree

const SettingsSchema = preload("res://shell/packs/settings_schema.gd")

var _passed: int
var _failed: int


func _initialize() -> void:
	var format_2: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://docs/vectors/settings.json"))
	for name: String in format_2:
		var expected: bool = name == "valid"
		var actual: bool = SettingsSchema.valid_settings(format_2[name], 2)
		_check("format-2/" + name, actual == expected and SettingsSchema.valid(format_2[name]) == actual)
	var format_3: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://docs/vectors/settings-3.json"))
	for name: String in format_3:
		var vector: Dictionary = format_3[name]
		var valid_settings: bool = SettingsSchema.valid_settings(vector["settings"], 3)
		var valid_presets: bool = SettingsSchema.valid_presets(vector["presets"], vector["settings"])
		_check("format-3/" + name, valid_settings == vector["validSettings"] and valid_presets == vector["validPresets"])
	print("GDScript settings vectors: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _check(name: String, passed: bool) -> void:
	if passed:
		_passed += 1
		print("PASS  GDScript " + name)
	else:
		_failed += 1
		printerr("FAIL  GDScript " + name)
