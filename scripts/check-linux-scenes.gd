extends SceneTree
## Compare actual instances of the original scenes and their exported remaps.


func _initialize() -> void:
	var scenes: Dictionary = {}
	for path: String in OS.get_cmdline_user_args():
		var scene := load(path) as PackedScene
		if scene == null or not scene.can_instantiate():
			printerr("Cannot instantiate ", path)
			quit(1)
			return
		var root := scene.instantiate()
		var nodes: Array[String] = []
		for child: Node in [root] + root.find_children("*", "", true, false):
			# Ignore generated controls whose names contain a process-local counter.
			if not str(child.name).begins_with("@"):
				nodes.append("%s %s %s" % [root.name, root.get_path_to(child), child.get_class()])
			# These become children only when the screens enter the tree.
			for member: String in ["confirmation", "_discovery"]:
				if member in child:
					child.get(member).free()
		scenes[path] = nodes
		root.free()
	if scenes.is_empty():
		quit(1)
		return
	print("Scene trees ", JSON.stringify(scenes))
	quit(0)
