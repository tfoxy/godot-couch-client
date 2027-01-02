extends SceneTree

const Settings = preload("res://shell/storage/player_settings.gd")

var passed := 0
var failed := 0


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func legacy(value: String) -> Settings:
	var file := FileAccess.open(Settings.PATH, FileAccess.WRITE)
	file.store_string(JSON.stringify({"player_name": value, "sound": true, "sound_volume": 35,
		"moving_effects": false, "keep_screen_on": false}))
	file.close()
	return Settings.new("Tablet")


func _initialize() -> void:
	var fresh := Settings.new("Tablet")
	check(fresh.player_name == "Tablet" and fresh.session_name == "", "no device name on first join")
	check(fresh.picture_resolution == 1.0, "full resolution by default")
	check(fresh.moving_effects and fresh.moving_particles and fresh.moving_background, "all motion starts on")
	var corrupt := FileAccess.open(Settings.PATH, FileAccess.WRITE)
	corrupt.store_string('{"player_name": "Unexpected", "keep_screen_on": false,}')
	corrupt.close()
	var defaults := Settings.new("GenericDevice")
	check(defaults.player_name == "Couch player" and defaults.session_name.is_empty()
			and defaults.keep_screen_on, "malformed settings load defaults")
	check(legacy("Tablet").session_name == "", "stored device default stays out of joins")
	var player := legacy("Alex")
	check(player.session_name == "Alex", "import a custom name")
	check(not fresh.auto_join and fresh.preferred_layer() == "A", "best layer, automatic join off")
	check(player.sound and player.sound_volume == 35 and not player.keep_screen_on and not player.moving_effects,
		"the other choices survive migration")
	check(player.picture_resolution == 1.0, "old settings default to full resolution")
	check(player.save_picture_resolution(0.75) == OK, "save a lower picture resolution")
	check(player.moving_particles and player.moving_background, "old shader choice leaves the new switches on")
	check(player.save_moving_particles(false) == OK and player.save_moving_background(false) == OK,
		"save the two new choices")
	check(player.save_name("Previous") == OK and Settings.new("Tablet").session_name == "Alex",
		"changing the stored player name leaves the imported name alone")
	var full := "🐈".repeat(64)
	check(player.save_session_name(full) == OK and player.player_name == "Previous", "a full display name")
	player.save_auto_join(true)
	player.save_local_prediction(false)
	player.save_extra_controls(false)
	var again := Settings.new("Tablet")
	check(again.session_name == full and again.player_name == "Previous" and again.auto_join
		and again.preferred_layer() == "C", "restart restores the two names, automatic join and layer")
	check(again.picture_resolution == 0.75, "later writes keep the resolution")
	check(again.save_picture_resolution(0.5) == OK and Settings.new().picture_resolution == 0.5,
		"the half resolution choice survives a restart")
	check(not again.moving_effects and not again.moving_particles and not again.moving_background,
		"later writes keep all three choices")
	again.save_moving_particles(true)
	var changed := Settings.new("Tablet")
	check(changed.moving_particles and not changed.moving_background and not changed.moving_effects,
		"changing particles leaves shaders and background alone")
	again.save_extra_controls(true)
	check(Settings.new("Tablet").preferred_layer() == "B", "extra controls without prediction")
	check(Settings.trim_session_name("a".repeat(255) + "🐈") == "a".repeat(255)
		and Settings.trim_session_name("a".repeat(257)).length() == 256, "whole characters within 256 bytes")
	check(Settings.trim_session_name(" \u00a0\n\u0085 ") == "", "blank names stay empty")
	again.save_session_name("")
	again.save_name("Renamed")
	check(Settings.new("Tablet").session_name.is_empty(), "clearing a name does not repeat migration")
	legacy("Tablet")
	check(Settings.new("Another model").session_name.is_empty(), "do not reimport the old device name")
	var padded := " " + "🐈".repeat(63) + "   "
	var names := {" Alex ": " Alex ", padded: padded, " \u00a0 ": "", "A\nB": "AB", "🐈".repeat(65): full}
	for name: String in names:
		var file := FileAccess.open(Settings.PATH, FileAccess.WRITE)
		file.store_string(JSON.stringify({"session_name": name}))
		file.close()
		check(Settings.new().session_name == names[name], "load a bounded, nonblank listed name unchanged: [%s]" % name)
	for invalid: Variant in [null, true, "0.5", 0.6, 0, 2, [], {}]:
		var file := FileAccess.open(Settings.PATH, FileAccess.WRITE)
		file.store_string(JSON.stringify({"picture_resolution": invalid}))
		file.close()
		check(Settings.new().picture_resolution == 1.0, "damaged resolution %s defaults to full" % str(invalid))
	DirAccess.remove_absolute(Settings.PATH)
	print("Session settings: %d passed, %d failed" % [passed, failed])
	quit(int(failed != 0))
