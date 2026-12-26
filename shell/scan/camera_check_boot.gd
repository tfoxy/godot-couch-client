extends Node
## Debug builds only: `-- --camera-check` replaces the launch scene with the camera check.

const ARGUMENT := "--camera-check"
const SCENE := "res://shell/scan/camera_check.tscn"


static func wanted(arguments: PackedStringArray, debug_build: bool) -> bool:
	return debug_build and ARGUMENT in arguments


func _ready() -> void:
	if not wanted(OS.get_cmdline_user_args(), OS.is_debug_build()):
		queue_free()
		return
	# The launch scene's first deferred calls need it to still be in the tree.
	for frame in 2:
		await get_tree().process_frame
	get_tree().change_scene_to_file(SCENE)
