extends SceneTree

const ShellApiV2 = preload("res://shell/api/shell_api_v2.gd")
const PackSettings = preload("res://shell/storage/pack_settings.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")
const VECTORS: String = "res://docs/vectors/core-api/settings.json"

var _passed: int
var _failed: int
var _signals: Array[Dictionary] = []


func _initialize() -> void:
	var cases: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(VECTORS))
	for name: String in cases:
		_replay(name, cases[name])
	_test_exact_ranges()
	_test_v1_range_types()
	_test_nested_edit()
	_test_queued_edits()
	print("Core API settings cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _replay(name: String, fixture: Dictionary) -> void:
	var manifest: Dictionary = fixture["manifest"].duplicate(true)
	var pack_id: String = "settings-" + name
	manifest["packId"] = pack_id
	var api: RefCounted = ShellApiV2.new(pack_id, "http://localhost", "Player")
	if fixture.has("stored"):
		_check(PackSettings.save(pack_id, fixture["stored"]) == OK, name + " saved fixture")
	if not api.has_method("_start_settings"):
		_check(false, name + " starts core-backed settings")
		return
	_check(api.call("_start_settings", manifest), name + " starts core-backed settings")
	api.connect("settings_changed", _record_signal.bind(api))
	for index: int in fixture["steps"].size():
		var step: Dictionary = fixture["steps"][index]
		var label: String = "%s %d %s" % [name, index + 1, step["method"]]
		_signals.clear()
		var before: Dictionary = api.call("settings_state")
		var effective_before: Dictionary = api.settings.duplicate(true)
		var path: String = PackSettings.PATH % pack_id
		var bytes_before: PackedByteArray = FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()
		var actual: Variant
		match step["method"]:
			"v1_resolve":
				var item: Dictionary = manifest["settings"][0]
				var resolved: Dictionary = PackSettings.resolve(manifest["settings"], {})
				var value: Variant = resolved.get(item["key"])
				actual = value == item["default"] and SettingsSchema.accepts(item, value)
			"change_current":
				var key: String = step["args"][0]
				actual = api.call("change_settings", {key: api.settings[key]})
			"restart":
				api.disconnect("settings_changed", _record_signal.bind(api))
				api = ShellApiV2.new(pack_id, "http://localhost", "Player")
				actual = api.call("_start_settings", manifest)
				api.connect("settings_changed", _record_signal.bind(api))
			"block_save":
				DirAccess.remove_absolute(path)
				actual = DirAccess.make_dir_recursive_absolute(path) == OK
			"unblock_save":
				actual = DirAccess.remove_absolute(path) == OK
			"invalid_variant":
				actual = api.call("change_settings", {"music": Vector2.ZERO})
			_:
				actual = api.callv(step["method"], step.get("args", []))
		var ok: bool = actual == step["expected"]
		if step.has("effective"):
			ok = ok and _matches(manifest, api.settings, step["effective"])
		if step.has("saved"):
			var stored: Dictionary = PackSettings._load_stored(pack_id)
			ok = ok and _matches(manifest, stored, step["saved"]) and api.call("settings_state")["saved"] == stored
		if step.has("signal"):
			ok = ok and _signals == [step["signal"]]
		else:
			ok = ok and _signals.is_empty()
		if actual is Dictionary and actual.get("ok", true) == false:
			var bytes_after: PackedByteArray = FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()
			ok = ok and before == api.call("settings_state") and effective_before == api.settings and bytes_before == bytes_after
		if not ok:
			printerr("Expected: %s\nActual: %s\nEffective: %s\nSignals: %s" % [step, actual, api.settings, _signals])
		_check(ok, label)
	api.disconnect("settings_changed", _record_signal.bind(api))


func _matches(manifest: Dictionary, values: Dictionary, expected: Dictionary) -> bool:
	if values != expected:
		return false
	for item: Dictionary in manifest["settings"]:
		var key: String = item["key"]
		if item["type"] == "range" and expected.has(key):
			if values[key] != expected[key] or not SettingsSchema.accepts(item, values[key]):
				return false
	return true


func _test_exact_ranges() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 72109
	var mismatches: int = 0
	for index: int in 2000:
		# Draw 53 random bits per significand and cover every decade.
		var bits: int = (rng.randi() << 21) | (rng.randi() >> 11)
		var value: float = (1.0 + 9.0 * bits / 9007199254740992.0) * pow(10.0, index % 13 - 10)
		var item: Dictionary = {"key": "amount", "type": "range", "label": "Amount",
			"min": value, "step": value, "max": value * 2.0, "default": value * 2.0}
		var resolved: Dictionary = PackSettings.resolve([item], {"amount": value})
		var saved: Error = PackSettings.save("random-ranges", resolved)
		var loaded: Dictionary = PackSettings.load_values("random-ranges", [item])
		if saved != OK or resolved.get("amount") != value or loaded.get("amount") != value \
				or not SettingsSchema.accepts(item, loaded.get("amount")):
			mismatches += 1
	_check(mismatches == 0, "2000 exact range round trips, %d mismatches" % mismatches)


func _test_v1_range_types() -> void:
	var amount: Dictionary = {"key": "amount", "type": "range", "label": "Amount",
		"min": 0.0, "max": 10.0, "step": 1.0, "default": 3.0}
	var value: Variant = PackSettings.load_values("v1-default", [amount])["amount"]
	_check(typeof(value) == TYPE_FLOAT and value / 2 == 1.5,
		"v1 integral range default divides as a float (got %s)" % type_string(typeof(value)))
	amount["default"] = 5.0
	var saved: Error = PackSettings.save("v1-saved", {"amount": 3.0})
	value = PackSettings.load_values("v1-saved", [amount])["amount"]
	_check(saved == OK and typeof(value) == TYPE_FLOAT and value / 2 == 1.5,
		"v1 saved integral range divides as a float (got %s)" % type_string(typeof(value)))


func _test_nested_edit() -> void:
	var api := ShellApiV2.new("nested-edit", "http://localhost", "Player")
	var music: Dictionary = {"key": "music", "type": "bool", "label": "Music", "default": true, "applies": "live"}
	var started: bool = api._start_settings({"format": 3, "settings": [music], "presets": []})
	var applied: Array[bool] = []
	var restore: Callable = func(live: Dictionary, _reconnect: Dictionary, _session: Dictionary) -> void:
		if live.get("music", true) == false:
			api.change_settings({"music": true})
	api.settings_changed.connect(restore)
	api.settings_changed.connect(func(live: Dictionary, _reconnect: Dictionary, _session: Dictionary) -> void:
		applied.append(live["music"]))
	var result: Dictionary = api.change_settings({"music": false})
	api.settings_changed.disconnect(restore)
	_check(started and result["ok"] and applied == [false, true] and applied.back() == api.settings.music
		and api.settings.music == api.settings_state().saved.music,
		"nested edits reach the second listener in order (applied %s, effective %s)" % [applied, api.settings.music])


func _test_queued_edits() -> void:
	var api := ShellApiV2.new("queued-edits", "http://localhost", "Player")
	var amount: Dictionary = {"key": "amount", "type": "range", "label": "Amount",
		"min": 0, "max": 10, "step": 1, "default": 3, "applies": "live"}
	var detail: Dictionary = {"key": "detail", "type": "bool", "label": "Detail",
		"default": true, "applies": "reconnect"}
	var started: bool = api._start_settings({"format": 3, "settings": [amount, detail], "presets": []})
	var first: Array = []
	var second: Array = []
	var edit: Callable = func(live: Dictionary, _reconnect: Dictionary, _session: Dictionary) -> void:
		first.append([live.amount, api.settings.amount])
		if live.amount == 1:
			api.change_settings({"amount": 2})
			api.change_settings({"amount": 3})
		elif live.amount == 2:
			api.begin_reconnect()
	var observe: Callable = func(live: Dictionary, _reconnect: Dictionary, _session: Dictionary) -> void:
		second.append([live.amount, api.settings.amount])
	api.settings_changed.connect(edit)
	api.settings_changed.connect(observe)
	var result: Dictionary = api.change_settings({"amount": 1, "detail": false})
	api.settings_changed.disconnect(edit)
	api.settings_changed.disconnect(observe)
	var expected: Array = [[1, 1], [2, 2], [3, 3]]
	var final: Dictionary = {"amount": 3, "detail": false}
	_check(started and result["ok"] and first == expected and second == expected
		and api.settings == final and api.settings_state().saved == final
		and PackSettings._load_stored("queued-edits") == final,
		"queued edits preserve live and promoted values (first %s, second %s)" % [first, second])


func _record_signal(live: Dictionary, reconnect: Dictionary, session: Dictionary, api: RefCounted) -> void:
	_signals.append({"live": live, "reconnect": reconnect, "session": session, "effective": api.settings.duplicate(true)})


func _check(ok: bool, label: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + label)
	if ok:
		_passed += 1
	else:
		_failed += 1
