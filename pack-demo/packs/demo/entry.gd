extends Node
## Replay the bundled recording using the shell's coreApi.

var _api: RefCounted
var _view: Node
var _show_digest: bool


func _shell_init(api: RefCounted) -> void:
	_api = api
	var settings: Dictionary = api.get("settings")
	var show_digest: Variant = settings.get("show_digest")
	print("[pack-demo] show_digest=%s" % str(show_digest))
	_show_digest = show_digest == true
	var replay_dir: String = api.call("data_dir", "replay")
	if replay_dir.is_empty():
		return
	_view = api.call("create_render_stream_view", {
		"RS_RECEIVER_RECORDING": "res://packs/demo/recording.rs24",
		"RS_RECEIVER_OUT": replay_dir.path_join("applied.json"),
		"RS_RECEIVER_MODE": "file",
	})
	if _view != null:
		_view.set("fit_presentation", true)
		_view.connect("finished", _on_finished)
		add_child(_view)


func _ready() -> void:
	if _view == null:
		_finish(1, "pack could not set up its replay view")


func _on_finished(code: int) -> void:
	if code != 0:
		_finish(code, "replay failed code=%d" % code)
		return
	var records: int = _view.call("_debug_replay_record_count")
	if records < 0:
		_finish(1, "pack did not instantiate RsCore")
		return
	print("[pack-demo] RsCore instantiated by pack")
	if _show_digest:
		var state: String = _view.call("debug_state_json")
		var hash: HashingContext = HashingContext.new()
		hash.start(HashingContext.HASH_SHA256)
		hash.update(state.to_utf8_buffer())
		print("[pack-demo] digest=%s records=%d" % [hash.finish().hex_encode(), records])

	var args: PackedStringArray = OS.get_cmdline_user_args()
	for arg: String in args:
		if arg.begins_with("--pack-shot="):
			if DisplayServer.get_name() == "headless":
				_finish(1, "pack screenshot needs a rendered runner")
				return
			await RenderingServer.frame_post_draw
			var path: String = arg.trim_prefix("--pack-shot=")
			DirAccess.make_dir_recursive_absolute(path.get_base_dir())
			# The viewport texture contains the fitted canvas, excluding window bars.
			if get_tree().root.get_texture().get_image().save_png(path) != OK:
				_finish(1, "pack screenshot could not be saved")
				return
	if "--leave-after-replay" in args or "--pack-quit" in args:
		_finish(0, "replay finished")


func _finish(code: int, reason: String) -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if "--pack-quit" in args and "--leave-after-replay" not in args:
		get_tree().quit(code)
	else:
		_api.call("leave", reason)
