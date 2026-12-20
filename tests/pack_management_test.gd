extends SceneTree

const PackIndex = preload("res://shell/packs/pack_index.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")
const PackSettings = preload("res://shell/storage/pack_settings.gd")
const PackSettingsScreen = preload("res://shell/ui/pack_settings_screen.gd")
const PacksScreen = preload("res://shell/ui/packs_screen.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")
const SETTINGS_SCENE = preload("res://shell/ui/pack_settings_screen.tscn")
const PACKS_SCENE = preload("res://shell/ui/packs_screen.tscn")

const SHA_A: String = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const SHA_B: String = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const SHA_C: String = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
const SHA_D: String = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
const SCHEMA: Array[Dictionary] = [
	{"key": "music", "type": "bool", "label": "Play\nmusic", "default": true},
	{"key": "speed", "type": "enum", "label": "Speed", "default": "slow", "options": [
		{"value": "slow", "label": "Slow"}, {"value": "fast", "label": "Go\tfast"},
	]},
	{"key": "volume", "type": "range", "label": "Volume", "min": 0.1, "max": 0.5,
		"step": 0.2, "default": 0.3},
	{"key": "tiny", "type": "range", "label": "Small", "min": 0.0, "max": 1e-20,
		"step": 1e-21, "default": 1e-21},
]
const DEFAULTS: Dictionary = {"music": true, "speed": "slow", "volume": 0.3, "tiny": 1e-21}

var _clock: int = 1700000000
var _passed: int
var _failed: int


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_values()
	_test_offset_ranges()
	await _test_pack_index_and_screen()
	await _test_forget_layout()
	print("Pack management cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _test_values() -> void:
	_check(PackSettings.load_values("vector", SCHEMA) == DEFAULTS, "missing settings resolve to defaults")
	_check(PackSettings.save("vector", {"speed": "fast", "volume": 0.5, "music": "yes",
		"removed": false, "tiny": 2e-21}) == OK, "writes the old settings fixture")
	var changed_schema: Array = SCHEMA.duplicate(true)
	changed_schema[1]["options"].pop_back()
	changed_schema[2]["step"] = 0.3
	changed_schema[2]["default"] = 0.4
	var values: Dictionary = PackSettings.load_values("vector", changed_schema)
	_check(values == (DEFAULTS.merged({"tiny": 2e-21, "volume": 0.4}, true)),
		"changed schema drops removed keys, wrong types, missing choices and off-step ranges")

	var screen := SETTINGS_SCENE.instantiate() as PackSettingsScreen
	root.add_child(screen)
	screen.present({"packId": "vector", "settings": SCHEMA})
	var fields: VBoxContainer = screen.get_node("%Fields")
	var music: CheckButton = fields.get_child(0)
	var speed: OptionButton = fields.get_child(2)
	var volume: HSlider = fields.get_child(4)
	var tiny: HSlider = fields.get_child(6)
	_check(music.text == "Play music" and speed.get_item_text(1) == "Go fast",
		"settings and enum labels use one-line display text")
	music.button_pressed = false
	speed.select(1)
	speed.item_selected.emit(1)
	volume.value = 0
	tiny.value = 3
	var chosen: Dictionary = PackSettings.load_values("vector", SCHEMA)
	_check(chosen["music"] == false and chosen["speed"] == "fast" and chosen["volume"] == 0.1
		and absf(chosen["tiny"] / 1e-21 - 3) < 1e-9,
		"settings screen saves the bool, enum and both range values on change")
	var range_row: HBoxContainer = fields.get_child(3)
	var range_value: Label = range_row.get_child(1)
	_check(range_value.text == "0.1", "settings screen shows the selected range value")
	_check(range_value.get_minimum_size().x > 0.0,
		"the range value keeps its width beside an expanding label")
	var reset: Button = screen.get_node("%Reset")
	reset.pressed.emit()
	_check(PackSettings.load_values("vector", SCHEMA) == DEFAULTS,
		"Reset to defaults persists all defaults")
	music = fields.get_child(0)
	speed = fields.get_child(2)
	volume = fields.get_child(4)
	_check(music.button_pressed and speed.selected == 0 and volume.value == 1,
		"Reset to defaults updates the controls")
	screen.queue_free()


func _test_offset_ranges() -> void:
	var ranges: Array[Dictionary] = [
		{"key": "amount", "type": "range", "label": "Amount", "default": 1000000.0,
			"min": 1000000.0, "max": 1000010.0, "step": 0.01},
		{"key": "amount", "type": "range", "label": "Amount", "default": 1000000000.0,
			"min": 1000000000.0, "max": 1000000000.1, "step": 0.01},
	]
	var ticks: Array[Array] = [[1, 2, 500, 1000], [1, 2, 5, 10]]
	for i: int in range(ranges.size()):
		var item: Dictionary = ranges[i]
		for tick: int in ticks[i]:
			var expected: float = SettingsSchema.range_value(item, tick)
			var result: Error = PackSettings.save("offset-range", {"amount": expected})
			var saved: Dictionary = PackSettings.load_values("offset-range", [item])
			var actual: float = saved["amount"]
			_check(result == OK and absf(actual - expected) <= 0.000001,
				"range starting at %.0f tick %d round-trips to %s (read %s)" % [
					item["min"], tick, String.num_scientific(expected), String.num_scientific(actual),
				])
	var off_grid: Dictionary = ranges[1].merged({"max": 1000000000.099}, true)
	_check(not SettingsSchema.accepts(off_grid, off_grid["max"]),
		"large range with a partial last step rejects an off-grid maximum")


func _test_pack_index_and_screen() -> void:
	var index := PackIndex.new(func() -> int: return _clock)
	var unused: Dictionary = _cache(index, "vector", SHA_A, "1.0")
	_cache(index, "another", SHA_C, "0.5")
	_clock += 1
	_cache(index, "vector", SHA_B, "2.0")
	_make_pack("legacy", SHA_D)
	var newest: Dictionary = index.newest_manifest("vector")
	_check(newest.get("packVersion") == "2.0", "selects the most recently used manifest for a pack ID")
	_check(not PackIndex._valid_cached_settings({"format": 2, "settings": [], "presets": null}),
		"cache re-check refuses a format-2 manifest that carries presets")
	_check(PackIndex._valid_cached_settings({"format": 3, "settings": [], "presets": []}),
		"cache re-check accepts a format-3 manifest with presets")
	var index_entries: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(PackIndex.PATH))
	var saved: Dictionary = index_entries.get("vector", {}).get(SHA_A, {})
	_check(saved == {"packVersion": "1.0", "publisherName": "Test publisher",
		"publisherId": "test", "size": 4.0, "lastUsedUnix": float(_clock - 1)}, "index contains all persisted mount metadata")
	_check(FileAccess.get_file_as_string(PackIndex.pack_dir("vector", SHA_A).path_join("manifest.json"))
		== JSON.stringify(unused) + "\n", "mount caches the exact verified inner manifest bytes")

	_clock += PackIndex.MAX_AGE_SECONDS - 1
	_check(index.prune(SHA_A) == OK, "startup cleanup can remove an unmounted pack on Linux")
	_check(FileAccess.file_exists(PackIndex.pack_dir("vector", SHA_A).path_join("pack.pck"))
		and FileAccess.file_exists(PackIndex.pack_dir("vector", SHA_B).path_join("pack.pck"))
		and not DirAccess.dir_exists_absolute(PackIndex.pack_dir("another", SHA_C)),
		"cleanup spares the mounted pack and the pack one second short of 30 days")
	var legacy: String = PackIndex.pack_dir("legacy", SHA_D).path_join("pack.pck")
	_clock = FileAccess.get_modified_time(legacy) + PackIndex.MAX_AGE_SECONDS
	_check(index.prune(SHA_A) == OK and not FileAccess.file_exists(legacy),
		"cleanup expires a cache created before the pack index")

	_clock += 1
	_cache(index, "vector", SHA_B, "2.0")
	var seed := TrustStore.new()
	_check(seed.approve("first", "First\npublisher", SHA_A, "http://first") == OK, "writes the first approval fixture")
	var screen := PACKS_SCENE.instantiate() as PacksScreen
	screen.pack_index = index
	screen.mounted_sha = SHA_A
	root.add_child(screen)
	screen.present()
	var cached: VBoxContainer = screen.get_node("%Cached")
	var status: Label = screen.get_node("%Status")
	var mounted_actions: HBoxContainer = cached.get_child(1).get_child(2)
	var remove_mounted: Button = mounted_actions.get_child(1)
	remove_mounted.pressed.emit()
	_check(status.text == "In use" and FileAccess.file_exists(PackIndex.pack_dir("vector", SHA_A).path_join("pack.pck")),
		"Remove refuses the mounted pack with In use")

	var selected: Array[Dictionary] = []
	screen.settings_requested.connect(func(manifest: Dictionary) -> void: selected.append(manifest))
	var open_settings: Button = mounted_actions.get_child(0)
	open_settings.pressed.emit()
	_check(selected.size() == 1 and selected[0]["sha256"] == SHA_B,
		"Settings on an older cache row opens the newest manifest")

	var unused_actions: HBoxContainer = cached.get_child(0).get_child(2)
	var remove_unused: Button = unused_actions.get_child(1)
	remove_unused.pressed.emit()
	_check(status.text.is_empty() and not DirAccess.dir_exists_absolute(PackIndex.pack_dir("vector", SHA_B))
		and index.list_packs().size() == 1, "Remove deletes the unmounted cache directory and its index entry")

	var trusted: VBoxContainer = screen.get_node("%Trusted")
	var before: Array[Dictionary] = TrustStore.new().approvals()
	var forget: Button = trusted.get_child(0).get_child(1)
	forget.pressed.emit()
	_check(TrustStore.new().approvals() == before, "pressing Forget keeps the publisher approvals")
	var prompt: CanvasLayer = screen.get_node_or_null("ForgetPublisher")
	_check(prompt != null and prompt.visible, "pressing Forget opens the publisher confirmation")
	if prompt == null:
		screen.queue_free()
		return
	await process_frame
	await process_frame
	var message: Label = prompt.get_node("%Message")
	var subject: Label = prompt.get_node("%Subject")
	_check(message.text == "Forget this publisher? Its packs will ask for approval again."
		and message.get_visible_line_count() > 0, "the confirmation message has visible text")
	_check(subject.visible and subject.text == "First publisher (first)",
		"the confirmation subject displays the sanitized publisher name and id")
	var cancel: Button = prompt.get_cancel_button()
	var ok: Button = prompt.get_ok_button()
	_check(cancel.text == "Cancel" and ok.text == "Forget" and cancel.has_focus(),
		"the confirmation shows Cancel and Forget with Cancel focused")
	cancel.pressed.emit()
	_check(not prompt.visible and TrustStore.new().approvals() == before, "Cancel keeps the approval")

	forget.pressed.emit()
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	root.push_input(escape)
	_check(not prompt.visible and TrustStore.new().approvals() == before, "Escape keeps the approval")

	forget.pressed.emit()
	screen.hide()
	_check(not prompt.visible, "hiding Packs hides its publisher confirmation")
	ok.pressed.emit()
	_check(TrustStore.new().approvals() == before, "a hidden publisher confirmation cannot forget an approval")
	screen.present()
	forget = trusted.get_child(0).get_child(1)
	forget.pressed.emit()
	screen.present()
	ok.pressed.emit()
	_check(not prompt.visible and TrustStore.new().approvals() == before,
		"presenting Packs clears the old confirmation")

	forget = trusted.get_child(0).get_child(1)
	forget.pressed.emit()
	_check(TrustStore.new().approve("second", "Second publisher", SHA_B, "http://second") == OK,
		"writes another approval while the confirmation is open")
	ok.pressed.emit()
	_check(not prompt.visible, "confirming Forget hides the prompt")
	var remaining: Array[Dictionary] = TrustStore.new().approvals()
	_check(remaining.size() == 1 and remaining[0]["id"] == "second",
		"confirmed Forget uses a fresh trust store and retains approvals written since the screen opened")
	screen.queue_free()


func _test_forget_layout() -> void:
	var publisher_name: String = "W".repeat(64)
	var publisher_id: String = "w".repeat(64)
	_check(TrustStore.new().approve(publisher_id, publisher_name, SHA_C, "http://long") == OK,
		"writes the maximum length publisher fixture")
	for window_size: Vector2i in [Vector2i(640, 360), Vector2i(1080, 2400)]:
		var viewport := SubViewport.new()
		viewport.size = window_size
		root.add_child(viewport)
		var screen := PACKS_SCENE.instantiate() as PacksScreen
		screen.pack_index = PackIndex.new()
		viewport.add_child(screen)
		screen.present()
		var trusted: VBoxContainer = screen.get_node("%Trusted")
		var forget: Button = trusted.get_child(-1).get_child(1)
		forget.pressed.emit()
		var prompt: CanvasLayer = screen.get_node_or_null("ForgetPublisher")
		if prompt == null:
			_check(false, "publisher confirmation is missing at %s px" % window_size)
			viewport.free()
			return
		await process_frame
		await process_frame
		var panel: Control = prompt.get_node("%Panel")
		var message: Label = prompt.get_node("%Message")
		var subject: Label = prompt.get_node("%Subject")
		var bounds := Rect2(Vector2.ZERO, Vector2(window_size)).grow(0.01)
		var fits: bool = prompt.visible
		for control: Control in [panel, prompt.get_ok_button(), prompt.get_cancel_button()]:
			fits = fits and bounds.encloses(control.get_global_transform() * Rect2(Vector2.ZERO, control.size))
		_check(fits, "publisher confirmation panel and buttons fit %s px" % window_size)
		var subject_width: float = subject.get_theme_font("font").get_string_size(subject.text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, subject.get_theme_font_size("font_size")).x
		_check(message.get_visible_line_count() > 0 and subject.get_visible_line_count() == 1
			and subject.text == "%s (%s)" % [publisher_name, publisher_id]
			and subject_width > subject.size.x
			and subject.autowrap_mode == TextServer.AUTOWRAP_OFF
			and subject.text_overrun_behavior == TextServer.OVERRUN_TRIM_ELLIPSIS,
			"publisher confirmation message and ellipsized subject fit %s px" % window_size)
		viewport.free()


func _make_pack(pack_id: String, sha: String) -> void:
	var path: String = PackIndex.pack_dir(pack_id, sha)
	DirAccess.make_dir_recursive_absolute(path)
	var pack: FileAccess = FileAccess.open(path.path_join("pack.pck"), FileAccess.WRITE)
	pack.store_string("pack")


func _cache(index: PackIndex, pack_id: String, sha: String, version: String) -> Dictionary:
	_make_pack(pack_id, sha)
	var manifest: Dictionary = {"packId": pack_id, "sha256": sha, "packVersion": version,
		"publisher": {"id": "test", "name": "Test publisher"}, "size": 4, "settings": SCHEMA.slice(0, 3)}
	var contents: String = JSON.stringify(manifest) + "\n"
	var result: Error = index.record_mount(manifest, contents.to_utf8_buffer())
	_check(result == OK, "records mount for %s %s" % [pack_id, version])
	return manifest


func _check(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("PASS  " + label)
	else:
		_failed += 1
		print("FAIL  " + label)
