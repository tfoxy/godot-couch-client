extends Node
## Replay the bundled recording using the shell's coreApi.

var _api: RefCounted
var _view: Node


func _shell_init(api: RefCounted) -> void:
	_api = api
	var replay_dir: String = api.call("data_dir", "replay")
	if replay_dir.is_empty():
		return
	_view = api.call("create_render_stream_view", {
		"RS_RECEIVER_RECORDING": "res://packs/demo/recording.rs8",
		"RS_RECEIVER_OUT": replay_dir.path_join("applied.json"),
		"RS_RECEIVER_MODE": "file",
	})
	if _view != null:
		_view.set("fit_presentation", true)
		_view.connect("finished", _on_finished)
		add_child(_view)


func _ready() -> void:
	if _view == null:
		push_error("pack could not set up its replay view")
		get_tree().quit(1)


func _on_finished(code: int) -> void:
	if code != 0:
		print("[pack-demo] replay failed code=%d" % code)
		get_tree().quit(code)
		return
	var records: int = _view.call("_debug_replay_record_count")
	if records < 0:
		push_error("pack did not instantiate RsCore")
		get_tree().quit(1)
		return
	print("[pack-demo] RsCore instantiated by pack")
	var state: String = _view.call("debug_state_json")
	var hash: HashingContext = HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(state.to_utf8_buffer())
	print("[pack-demo] digest=%s records=%d" % [hash.finish().hex_encode(), records])

	var args: PackedStringArray = OS.get_cmdline_user_args()
	for arg: String in args:
		if arg.begins_with("--pack-shot="):
			if DisplayServer.get_name() == "headless":
				push_error("pack screenshot needs a rendered runner")
				get_tree().quit(1)
				return
			await RenderingServer.frame_post_draw
			var path: String = arg.trim_prefix("--pack-shot=")
			DirAccess.make_dir_recursive_absolute(path.get_base_dir())
			# The viewport texture contains the fitted canvas, excluding window bars.
			if get_tree().root.get_texture().get_image().save_png(path) != OK:
				get_tree().quit(1)
				return
	if "--leave-after-replay" in args:
		_api.call("leave", "replay finished")
	elif "--pack-quit" in args:
		get_tree().quit(0)
