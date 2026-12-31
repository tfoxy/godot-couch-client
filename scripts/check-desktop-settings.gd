extends SceneTree
## Inspect the settings from an exported desktop PCK using the editor.


func _initialize() -> void:
	var expected: Dictionary = {
		"application/config/version": OS.get_environment("COUCHCLIENT_VERSION_NAME"),
		"application/run/main_scene": "res://desktop_boot.tscn",
		"debug/file_logging/enable_file_logging.pc": false,
	}
	var platform: String = OS.get_cmdline_user_args()[0]
	if platform == "linux":
		expected.merge({
			"application/config/name": "io.github.tfoxy.godotcouch",
			"rendering/renderer/rendering_method.linuxbsd": "forward_plus",
			"rendering/rendering_device/driver.linuxbsd": "vulkan",
			"display/window/size/mode.linuxbsd": Window.MODE_FULLSCREEN,
		})
	for key: String in expected:
		if ProjectSettings.get_setting(key) != expected[key]:
			printerr("[desktop-settings] %s: expected %s, got %s" % [key, expected[key], ProjectSettings.get_setting(key)])
			quit(1)
			return
	print("[desktop-settings] %d/%d passed" % [expected.size(), expected.size()])
	quit(0)
