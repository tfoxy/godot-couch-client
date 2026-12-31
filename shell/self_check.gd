extends Node
## Desktop bootstrap. Loading the real scene without adding it to the tree avoids
## discovery sockets and initialization that consumes saved recovery markers.

const SHELL_SCENE := "res://shell.tscn"
const EXTENSIONS: Array[StringName] = [&"CouchCore", &"RsCore"]
## Sentences written without spaces. An export without ICU's data cannot find the places to break them
## (internationalization/locale/include_text_server_data).
const UNSPACED := {
	"th": "กรุณาตรวจสอบว่าเกมเปิดอยู่บนคอมพิวเตอร์",
	"ja": "パソコンでゲームが起動していることを確認してください。",
	"zh": "请确认电脑上的游戏已经打开。",
}


func _ready() -> void:
	if OS.get_name() == "Linux":
		get_window().title = "Godot Couch"
	if "--self-check" in OS.get_cmdline_user_args():
		_self_check()
	else:
		_launch.call_deferred()


func _launch() -> void:
	if get_tree().change_scene_to_file(SHELL_SCENE) != OK:
		get_tree().quit(1)


func _self_check() -> void:
	var loaded: Array[StringName] = []
	for extension: StringName in EXTENSIONS:
		if ClassDB.class_exists(extension) and ClassDB.can_instantiate(extension):
			loaded.append(extension)
	var scene := ResourceLoader.load(SHELL_SCENE, "PackedScene") as PackedScene
	var scene_ok := _scene_is_loadable(scene)
	var version: String = ProjectSettings.get_setting("application/config/version", "")
	var line_breaks := _breaks_unspaced_sentences()
	var ok := scene_ok and line_breaks and loaded.size() == EXTENSIONS.size() and not version.is_empty()
	print(JSON.stringify({"ok": ok, "version": version, "extensions": loaded, "main_scene": scene_ok,
		"line_breaks": line_breaks}))
	get_tree().quit(0 if ok else 1)


func _breaks_unspaced_sentences() -> bool:
	var server := TextServerManager.get_primary_interface()
	var found := true
	for language: String in UNSPACED:
		var shaped := server.create_shaped_text()
		server.shaped_text_add_string(shaped, UNSPACED[language], ThemeDB.fallback_font.get_rids(), 16, {}, language)
		# Narrower than any word, and only at real break places: each line is a start and an end.
		var lines := server.shaped_text_get_line_breaks(shaped, 1.0, 0,
			TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND)
		found = found and lines.size() > 2
		server.free_rid(shaped)
	return found


func _scene_is_loadable(scene: PackedScene) -> bool:
	if scene == null or not scene.can_instantiate():
		return false
	var state := scene.get_state()
	for property: int in state.get_node_property_count(0):
		if state.get_node_property_name(0, property) == &"script":
			var script := state.get_node_property_value(0, property) as Script
			return script != null and script.can_instantiate()
	return false
