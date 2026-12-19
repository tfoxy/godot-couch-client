extends SceneTree
## Run the real shell and check the hosts screen after it returns from a connection or session.

const ShellScene = preload("res://shell.tscn")
const Shell = preload("res://shell.gd")


func _initialize() -> void:
	_test.call_deferred()


func _test() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var expected: String = ""
	var shot: String = ""
	for arg: String in args:
		if arg.begins_with("--expect-hosts-status="):
			expected = arg.trim_prefix("--expect-hosts-status=")
		elif arg.begins_with("--hosts-shot="):
			shot = arg.trim_prefix("--hosts-shot=")
	var shell := ShellScene.instantiate() as Shell
	root.add_child(shell)
	var state: Shell.State = await shell.state_changed
	if state == Shell.State.RUNNING:
		state = await shell.state_changed
	var status: Label = shell.get_node("HostsScreen").get_node("%Status")
	var matches: bool = status.text == expected
	if "--expect-network-error" in args:
		matches = status.text == "Could not reach the host"
	if state != Shell.State.HOSTS or not status.is_visible_in_tree() or not matches:
		print("FAIL  expected hosts screen with %s, got %s" % [expected, status.text])
		quit(1)
		return
	if not shot.is_empty():
		await RenderingServer.frame_post_draw
		if root.get_texture().get_image().save_png(shot) != OK:
			print("FAIL  could not save hosts screenshot")
			quit(1)
			return
	print("PASS  hosts screen: " + status.text)
	quit(0)
