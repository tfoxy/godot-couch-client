extends SceneTree
## Builds a valid PCK from a fixture entry scene.


func _initialize() -> void:
	var packer: PCKPacker = PCKPacker.new()
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if packer.pck_start(args[0]) != OK:
		quit(1)
		return
	if packer.add_file("res://packs/vector/entry.tscn", args[1]) != OK:
		quit(1)
		return
	if "--out-of-prefix" in args and packer.add_file("res://outside.txt", args[1]) != OK:
		quit(1)
		return
	quit(0 if packer.flush() == OK else 1)
