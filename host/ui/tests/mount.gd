extends SceneTree
## Load the UI pack before the test script's preloads are resolved.


func _initialize() -> void:
	_mount.call_deferred()


func _mount() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1 or not ProjectSettings.load_resource_pack(args[0]):
		push_error("Could not mount host UI pack")
		quit(1)
		return
	var script := load("res://tests/ui.gd") as GDScript
	if script == null or not script.can_instantiate():
		push_error("Could not load packed UI tests")
		quit(1)
		return
	set_script(script)
	call_deferred("_run")
