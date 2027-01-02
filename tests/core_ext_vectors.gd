extends SceneTree

const CORE_CLASS: StringName = &"CouchCore"
const VECTOR_ROOT: String = "res://docs/vectors/"

var _passed: int
var _failed: int
var _calls: int


func _initialize() -> void:
	if not ClassDB.class_exists(CORE_CLASS):
		printerr("FAIL  CouchCore is not registered")
		quit(1)
		return
	for suite: String in ["settings", "metrics", "health"]:
		var cases: Dictionary = _read_vectors("core/" + suite + ".json")
		for name: String in cases:
			_check("core/" + suite + "/" + name, _replay(cases[name]))
	for suite: String in ["v1", "players", "refused-offer", "other-page", "secure", "refusals", "aspect", "languages", "profile", "movement", "gestures", "predicted-drag", "guest-module", "guest-snapshot", "guest-batch", "pairing", "pairing-offer", "pairing-session"]:
		var sessions: Dictionary = _read_vectors("session/" + suite + ".json")
		if sessions.is_empty():
			_check("session/" + suite + " has cases", false)
		for name: String in sessions:
			_check("session/" + suite + "/" + name, not sessions[name].is_empty() and _replay(sessions[name]))
	_validation_vectors()
	_check("player list calls during a session (typed replies)", _check_player_list_calls())
	_check("typed replies and stored JSON", _check_variants())
	_check("independent sessions and malformed JSON", _check_sessions())
	_check("1000 live sessions return to zero", _check_lifecycle())
	print("CouchCore cases: %d passed, %d failed, 0 skipped (%d vector calls)" % [_passed, _failed, _calls])
	quit(int(_failed != 0))


func _read_vectors(path: String) -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(VECTOR_ROOT + path))


func _new_core() -> RefCounted:
	return ClassDB.instantiate(CORE_CLASS) as RefCounted


func _call(core: RefCounted, method: String, input: Variant) -> Variant:
	var response: String = core.call(&"call_json", method, JSON.stringify(input, "", true, true))
	return JSON.parse_string(response)


# Godot parses JSON numbers as floats. Compare recursively, including JSON types,
# object keys and array order, with numeric equality for every number.
func _json_equal(actual: Variant, expected: Variant) -> bool:
	if (actual is float or actual is int) and (expected is float or expected is int):
		return actual == expected
	if typeof(actual) != typeof(expected):
		return false
	if actual is Dictionary:
		if actual.size() != expected.size():
			return false
		for key: String in actual:
			if not expected.has(key) or not _json_equal(actual[key], expected[key]):
				return false
		return true
	if actual is Array:
		if actual.size() != expected.size():
			return false
		for i: int in actual.size():
			if not _json_equal(actual[i], expected[i]):
				return false
		return true
	return actual == expected


func _replay(calls: Array, typed: bool = false) -> bool:
	var core: RefCounted = _new_core()
	for index: int in calls.size():
		var step: Dictionary = calls[index]
		var actual: Variant
		if typed:
			actual = core.call(&"call_value", step["method"], JSON.stringify(step["input"], "", true, true))
		else:
			actual = _call(core, step["method"], step["input"])
		_calls += 1
		if not _json_equal(actual, step["expected"]):
			printerr("call %d %s\n  expected: %s\n  actual:   %s" % [
				index + 1, step["method"], JSON.stringify(step["expected"], "", true, true),
				JSON.stringify(actual, "", true, true)])
			return false
	return true


func _check_player_list_calls() -> bool:
	var cases: Dictionary = _read_vectors("session/players.json")
	var calls: Array = cases["return-by-player-id"].duplicate()
	# Parse both a valid and a malformed snapshot on the same handle as the join.
	calls.insert(1, cases["full-list"][0])
	calls.insert(2, cases["bad-json"][0])
	return _replay(calls, true)


func _validation_vectors() -> void:
	var format_2: Dictionary = _read_vectors("settings.json")
	for name: String in format_2:
		_check("format-2/" + name, _replay([{
			"method": "validate_settings", "input": {"format": 2, "settings": format_2[name]},
			"expected": {"ok": name == "valid"}}]))
	var format_3: Dictionary = _read_vectors("settings-3.json")
	for name: String in format_3:
		var vector: Dictionary = format_3[name]
		_check("format-3/" + name, _replay([{
			"method": "validate_settings", "input": {"format": 3, "settings": vector["settings"]},
			"expected": {"ok": vector["validSettings"]}}, {
			"method": "validate_presets", "input": {"settings": vector["settings"], "presets": vector["presets"]},
			"expected": {"ok": vector["validPresets"]}}]))


func _check_variants() -> bool:
	var core: RefCounted = _new_core()
	if not core.has_method(&"parse_json"):
		return false
	var reply: Dictionary = core.call(&"call_value", "footprint", "{}")
	var parsed: Dictionary = core.call(&"parse_json", '{"items":[9007199254740993,1.5,true,null,"text"]}')
	var items: Array = parsed["items"]
	return reply == {"ok": true, "buffers": 0, "retained": 0} and reply["buffers"] is int \
		and items[0] is int and items[1] is float and items == [9007199254740993, 1.5, true, null, "text"] \
		and core.call(&"parse_json", '[1,]') == null


func _check_sessions() -> bool:
	var first: RefCounted = _new_core()
	var second: RefCounted = _new_core()
	var started: Variant = _call(first, "metrics_start", {"run": 1, "t_us": 0, "frame_basis": "drawn"})
	var invalid: String = first.call(&"call_json", "metrics_stop", "{")
	var unknown: Variant = _call(second, "unknown", {})
	return started == {"ok": true} \
		and JSON.parse_string(invalid) == {"error": "invalid_json"} \
		and unknown == {"error": "unknown_method"} \
		and _json_equal(_call(first, "footprint", {}), {"ok": true, "buffers": 1240, "retained": 0}) \
		and _json_equal(_call(second, "footprint", {}), {"ok": true, "buffers": 0, "retained": 0})


func _live_sessions() -> int:
	return ClassDB.class_call_static(CORE_CLASS, &"live_session_count")


func _check_lifecycle() -> bool:
	if _live_sessions() != 0:
		return false
	var instances: Array[RefCounted] = []
	for i: int in 1000:
		instances.append(_new_core())
		var started: Variant = _call(instances[i], "metrics_start", {"run": 1, "t_us": 0, "frame_basis": "drawn"})
		if started != {"ok": true}:
			return false
	var before: int = _live_sessions()
	instances.clear()
	var after: int = _live_sessions()
	print("CouchCore live sessions before/after freeing: %d/%d" % [before, after])
	return before == 1000 and after == 0


func _check(name: String, passed: bool) -> void:
	if passed:
		_passed += 1
		print("PASS  " + name)
	else:
		_failed += 1
		printerr("FAIL  " + name)
