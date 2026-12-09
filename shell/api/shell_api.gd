extends RefCounted
## The shell's coreApi 1 session object.

const RenderStreamView = preload("res://shell/render_stream/render_stream_view.gd")

const CORE_API: int = 1

var core_api: int = CORE_API
var shell_version: String = ProjectSettings.get_setting("application/config/version")
var host_origin: String = "http://127.0.0.1:13337"
var player_name: String = "Native client"
var settings: Dictionary = {}

var _tree: SceneTree
var _pack_id: String
var _developer_args: Dictionary[String, String]


func _init(tree: SceneTree, pack_id: String) -> void:
	_tree = tree
	_pack_id = pack_id
	RsConfig._parse_args()
	_developer_args = RsConfig._args
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--host-origin="):
			host_origin = arg.trim_prefix("--host-origin=")
		elif arg.begins_with("--player-name="):
			player_name = arg.trim_prefix("--player-name=")


func config(key: String, fallback: String = "") -> String:
	var value: String = OS.get_environment(key)
	if value == "":
		value = _developer_args.get(key, "")
	return fallback if value == "" else value


func safe_area() -> Rect2i:
	var area: Rect2i = DisplayServer.get_display_safe_area()
	area.position -= DisplayServer.window_get_position()
	return area


func set_keep_screen_on(on: bool) -> void:
	DisplayServer.screen_set_keep_on(on)


func leave(reason: String) -> void:
	self.log("leaving: " + reason)
	_tree.quit(0)


func log(text: String) -> void:
	print("[pack] " + text)


func data_dir(name: String) -> String:
	var segment: RegEx = RegEx.create_from_string("\\A[a-z0-9][a-z0-9_-]{0,31}\\z")
	if segment.search(name) == null:
		self.log("invalid data directory name: " + JSON.stringify(name))
		return ""
	if not _pack_id.is_valid_filename() or _pack_id in [".", ".."]:
		self.log("invalid pack ID for data directory")
		return ""
	var path: String = ProjectSettings.globalize_path("user://pack-data").path_join(_pack_id).path_join(name)
	if DirAccess.make_dir_recursive_absolute(path) != OK:
		self.log("cannot create data directory: " + path)
		return ""
	# An existing directory can still be read-only.
	var probe_path: String = path.path_join(".write-test-" + Crypto.new().generate_random_bytes(16).hex_encode())
	var probe: FileAccess = FileAccess.open(probe_path, FileAccess.WRITE)
	if probe == null:
		self.log("cannot write to data directory: " + path)
		return ""
	probe.close()
	if DirAccess.remove_absolute(probe_path) != OK:
		self.log("cannot clean up data directory: " + path)
		return ""
	return path


func create_render_stream_view(options: Dictionary) -> Node:
	var receiver_args: Dictionary[String, String] = _developer_args.duplicate()
	for key: Variant in options:
		if not key is String or not key.begins_with("RS_RECEIVER_") or not options[key] is String:
			self.log("invalid render stream option: " + JSON.stringify(key))
			return null
		if receiver_args.get(key, "") == "":
			receiver_args[key] = options[key]
	return RenderStreamView.new(receiver_args)
