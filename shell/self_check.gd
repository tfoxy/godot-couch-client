extends Node
## Desktop bootstrap. Loading the real scene without adding it to the tree avoids
## discovery sockets and initialization that consumes saved recovery markers.

const SHELL_SCENE := "res://shell.tscn"
const EXTENSIONS: Array[StringName] = [&"CouchCore", &"RsCore"]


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
	var ok := scene_ok and loaded.size() == EXTENSIONS.size() and not version.is_empty()
	print(JSON.stringify({"ok": ok, "version": version, "extensions": loaded, "main_scene": scene_ok}))
	get_tree().quit(0 if ok else 1)


func _scene_is_loadable(scene: PackedScene) -> bool:
	if scene == null or not scene.can_instantiate():
		return false
	var state := scene.get_state()
	for property: int in state.get_node_property_count(0):
		if state.get_node_property_name(0, property) == &"script":
			var script := state.get_node_property_value(0, property) as Script
			return script != null and script.can_instantiate()
	return false
