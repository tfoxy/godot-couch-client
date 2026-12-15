extends SceneTree
## Compare the desktop replay and letterbox captures in a common pixel format.


func _initialize() -> void:
	var directory: String = OS.get_cmdline_user_args()[0]
	var oracle: Image = _load_rgb(directory.path_join("oracle/shots/seq-1.png"))
	var replay: Image = _load_rgb(directory.path_join("desktop-replay.png"))
	var window: Image = _load_rgb(directory.path_join("desktop-letterbox.png"))
	var viewport: Image = _load_rgb(directory.path_join("desktop-letterbox-viewport.png"))
	if oracle == null or replay == null or window == null or viewport == null:
		push_error("Could not load all desktop screenshots")
		quit(1)
		return
	if oracle.get_size() != Vector2i(640, 360) or not _same_pixels(oracle, replay):
		push_error("Desktop replay differs from the receiver oracle")
		quit(1)
		return
	var visible: Rect2i = Rect2i(0, 30, 960, 540)
	if window.get_size() != Vector2i(960, 600) or not _same_pixels(window.get_region(visible), viewport):
		push_error("Letterbox capture differs from the fitted viewport")
		quit(1)
		return
	print("[shell-desktop] exact RGB matches: 640x360 oracle/replay, 960x540 letterbox content")
	quit(0)


func _load_rgb(path: String) -> Image:
	var image: Image = Image.load_from_file(path)
	if image != null:
		image.convert(Image.FORMAT_RGB8)
	return image


func _same_pixels(a: Image, b: Image) -> bool:
	return a.get_size() == b.get_size() and a.get_data() == b.get_data()
