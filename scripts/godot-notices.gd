extends SceneTree
## Writes the Godot Engine notices a shell build ships into the directory given after `--`:
## LICENSE (the engine's license) and COPYRIGHT (its third-party components and their license
## texts). Both come from the running engine, so they match the 4.5.1 release the build checks.

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1:
		push_error("usage: godot --headless --script godot-notices.gd -- <out-dir>")
		quit(2)
		return
	var out: String = args[0]
	var license := Engine.get_license_text()
	var components: Array[Dictionary] = Engine.get_copyright_info()
	var texts: Dictionary = Engine.get_license_info()
	if license.is_empty() or components.is_empty() or texts.is_empty():
		push_error("the engine reported no license information")
		quit(1)
		return
	var lines := PackedStringArray([
		"This app uses Godot Engine, which includes the third-party components below.", ""])
	for component: Dictionary in components:
		lines.append(str(component["name"]))
		for part: Dictionary in component["parts"]:
			lines.append("  Files: " + ", ".join(part["files"]))
			for holder: String in part["copyright"]:
				lines.append("  Copyright: " + holder)
			lines.append("  License: " + str(part["license"]))
		lines.append("")
	for name: String in texts:
		lines.append_array(["License: " + name, "", str(texts[name]).strip_edges(), ""])
	var ok := DirAccess.make_dir_recursive_absolute(out) == OK
	ok = ok and _write(out.path_join("LICENSE"),
		"This app uses Godot Engine, available under the following license:\n\n" + license.strip_edges() + "\n")
	ok = ok and _write(out.path_join("COPYRIGHT"), "\n".join(lines))
	quit(0 if ok else 1)


func _write(path: String, text: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("cannot write %s: %s" % [path, error_string(FileAccess.get_open_error())])
		return false
	file.store_string(text)
	return true
