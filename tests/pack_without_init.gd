extends SceneTree
## Builds a valid PCK whose entry scene lacks the initialization hook.


func _initialize() -> void:
	var packer: PCKPacker = PCKPacker.new()
	var destination: String = OS.get_cmdline_user_args()[0]
	if packer.pck_start(destination) != OK:
		quit(1)
		return
	if packer.add_file("res://fixture/entry.tscn", "res://tests/pack_without_init.tscn") != OK:
		quit(1)
		return
	quit(0 if packer.flush() == OK else 1)
