extends SceneTree

const ShellScene = preload("res://shell.tscn")
const Shell = preload("res://shell.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")
const OTHER_KEY: String = "%064d" % 9
const PACK_ENTRY: String = "res://packs/vector/entry.tscn"

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	_test.call_deferred()


func _test() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var conflict: bool = "--conflict" in args
	var save_fails: bool = "--save-fails" in args
	var approve: bool = "--approve" in args or conflict or save_fails
	var origin: String = args[0].trim_prefix("--connect=")
	var fingerprint: String = args[1]
	var shell := ShellScene.instantiate() as Shell
	root.add_child(shell)
	var state: Shell.State = await shell.state_changed
	var screen := shell.get_node_or_null("ApprovePublisher") as Control
	if state != Shell.State.APPROVE or screen == null:
		_check("approval screen is the next shell child", false)
		_finish()
		return
	await process_frame

	_check("approval screen is visible before downloading or mounting any pack",
		screen.is_visible_in_tree() and not ResourceLoader.exists(PACK_ENTRY)
		and not DirAccess.dir_exists_absolute("user://packs"))
	var fingerprint_label: Label = screen.get_node("%Fingerprint")
	_check("fingerprint label groups 16 blocks on two lines", fingerprint_label.text == fingerprint)
	var name_label: Label = screen.get_node("%PublisherName")
	var id_label: Label = screen.get_node("%PublisherId")
	var origin_label: Label = screen.get_node("%Origin")
	var warning: Label = screen.get_node("%Warning")
	_check("publisher identity, origin and warning are visible", name_label.text == "Test publisher"
		and id_label.text == "test" and origin_label.text == origin
		and warning.text == "A client pack can run code on this device. Approve only publishers you trust."
		and name_label.is_visible_in_tree() and id_label.is_visible_in_tree()
		and origin_label.is_visible_in_tree() and warning.is_visible_in_tree())
	var cancel_button: Button = screen.get_node("%Cancel")
	var approve_button: Button = screen.get_node("%Approve")
	_check("Cancel has initial focus", root.gui_get_focus_owner() == cancel_button)

	if conflict:
		_check("save a different key while the prompt is open",
			TrustStore.new().approve("test", "Earlier publisher", OTHER_KEY, origin) == OK)
	if save_fails:
		DirAccess.make_dir_absolute("user://trust.json")
	var decisions: Array[bool] = []
	screen.connect("decided", func(approved: bool) -> void: decisions.append(approved))
	if approve:
		approve_button.pressed.emit()
	else:
		var enter := InputEventAction.new()
		enter.action = &"ui_accept"
		enter.pressed = true
		root.push_input(enter)
		var release := enter.duplicate() as InputEventAction
		release.pressed = false
		root.push_input(release)
	_check("button emits the selected decision", decisions == [approve])
	var status: Label = shell.get_node("HostsScreen").get_node("%Status")
	if conflict:
		_check("changed publisher key returns to hosts with the reason", shell._state == Shell.State.HOSTS
			and status.is_visible_in_tree() and status.text == "Publisher key changed since you approved it")
		var entries: Array[Dictionary] = TrustStore.new().approvals()
		_check("stale approval preserves the key saved by the other launch",
			entries.size() == 1 and entries[0]["fingerprint"] == OTHER_KEY)
		_check("stale approval leaves pack untouched", not ResourceLoader.exists(PACK_ENTRY)
			and not DirAccess.dir_exists_absolute("user://packs"))
	elif save_fails:
		_check("failed approval write returns to hosts with the reason", shell._state == Shell.State.HOSTS
			and status.is_visible_in_tree() and status.text == "cannot save publisher approval")
		_check("failed approval write leaves pack untouched", not ResourceLoader.exists(PACK_ENTRY)
			and not DirAccess.dir_exists_absolute("user://packs"))
	elif approve:
		var approvals := TrustStore.new()
		var entries: Array[Dictionary] = approvals.approvals()
		_check("Approve saves the original name, publisher key and origin", entries.size() == 1
			and entries[0]["id"] == "test"
			and entries[0]["name"] == "Test\npublisher"
			and entries[0]["fingerprint"] == fingerprint.replace(" ", "").replace("\n", "")
			and entries[0]["origin"] == origin)
		state = await shell.state_changed
		_check("pack script runs only after approval was written", state == Shell.State.RUNNING
			and shell._entry.name == "ApprovedEntry" and shell._entry.get_meta("saw_approval", false) == true)
	else:
		_check("Cancel returns to hosts with the reason", shell._state == Shell.State.HOSTS
			and status.is_visible_in_tree() and status.text == "Publisher not approved")
		_check("Cancel leaves approvals and pack untouched", not FileAccess.file_exists("user://trust.json")
			and not ResourceLoader.exists(PACK_ENTRY) and not DirAccess.dir_exists_absolute("user://packs"))
	_finish()


func _finish() -> void:
	print("Godot approval UI cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _check(name: String, passed: bool) -> void:
	if passed:
		_passed += 1
		print("PASS  " + name)
	else:
		_failed += 1
		print("FAIL  " + name)
