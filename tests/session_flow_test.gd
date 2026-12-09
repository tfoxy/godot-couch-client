extends SceneTree

const ShellScene = preload("res://shell.tscn")
const Shell = preload("res://shell.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	_test.call_deferred()


func _test() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if "--test-debug-name" in args:
		await _test_debug_name()
		_finish()
		return
	var origin: String = args[0].trim_prefix("--test-origin=")
	var shell := ShellScene.instantiate() as Shell
	var states: Array[Shell.State] = []
	shell.state_changed.connect(func(state: Shell.State) -> void: states.append(state))
	root.add_child(shell)
	var hosts: Control = shell.get_node("HostsScreen")
	var status: Label = hosts.get_node("%Status")
	var connect_button: Button = hosts.get_node("%Connect")
	_check(hosts.is_visible_in_tree() and status.text.is_empty()
		and hosts._discovery.is_processing(), "opens on hosts and starts discovery")
	var name_field: LineEdit = hosts.get_node("%PlayerName")
	name_field.text = "  Living room player  "
	var address: LineEdit = hosts.get_node("%Address")
	address.text = origin.trim_prefix("http://")
	address.text_submitted.emit(address.text)
	var connecting: Control = shell.get_node("ConnectingView")
	_check(not hosts.is_visible_in_tree() and not hosts._discovery.is_processing() and connecting.is_visible_in_tree(),
		"typing a host shows Connecting and stops discovery")
	var cancel: Button = connecting.get_node("%Cancel")
	cancel.pressed.emit()
	_check(hosts.is_visible_in_tree() and status.text == "Connection cancelled"
		and hosts._discovery.is_processing(), "cancelling an active request returns to hosts")

	address.text_submitted.emit(address.text)
	var state: Shell.State = await shell.state_changed
	_check(state == Shell.State.RUNNING and not connecting.is_visible_in_tree(), "verified pack enters Running")
	var first: Node = shell._entry
	if first == null:
		_finish()
		return
	var api: RefCounted = first.get_meta("api")
	_check(api.host_origin == origin and api.player_name == "Living room player"
		and PlayerSettings.new().player_name == api.player_name, "session receives the chosen origin and saved name")
	_check(shell._saved_hosts.list().size() == 1 and shell._saved_hosts.list()[0].origin == origin,
		"successful session remembers the host")
	paused = true
	_check(not first.can_process(), "the pack entry stops processing while paused")
	api.leave("fixture finished")
	state = await shell.state_changed
	_check(state == Shell.State.HOSTS and status.is_visible_in_tree() and status.text == "fixture finished"
		and not first.is_inside_tree(), "api.leave frees the entry and shows the reason on hosts")
	_check(not paused and connect_button.can_process(), "api.leave while paused restores hosts input")
	paused = false

	var saved: VBoxContainer = hosts.get_node("%Saved")
	var row: HBoxContainer = saved.get_child(-1) as HBoxContainer
	if row == null:
		_check(false, "saved host has a Connect and Forget row")
		_finish()
		return
	var choose: Button = row.get_child(0)
	choose.pressed.emit()
	state = await shell.state_changed
	_check(state == Shell.State.RUNNING and is_instance_valid(shell._entry) and shell._entry != first
		and not OS.is_restart_on_exit_set(), "connecting to the same SHA instantiates a new entry in this process")
	var leave_dialog: ConfirmationDialog = shell.get_node("LeaveSession")
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	paused = true
	root.push_input(escape)
	_check(leave_dialog.visible and leave_dialog.get_ok_button().text == "Leave"
		and leave_dialog.get_cancel_button().text == "Stay", "Escape shows Leave and Stay while paused")
	_check(leave_dialog.get_cancel_button().can_process(), "Stay can receive input while paused")
	leave_dialog.get_cancel_button().pressed.emit()
	await process_frame
	_check(not leave_dialog.visible and shell._state == Shell.State.RUNNING, "Stay continues the session")
	shell.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	_check(leave_dialog.visible, "Android back requests the leave confirmation")
	_check(leave_dialog.get_ok_button().can_process(), "Leave can receive input while paused")
	leave_dialog.get_ok_button().pressed.emit()
	_check(shell._state == Shell.State.HOSTS and status.is_visible_in_tree() and status.text == "left by user",
		"Leave returns to hosts with the user reason")
	_check(not paused and connect_button.can_process(), "Leave while paused restores hosts input")
	row = saved.get_child(-1)
	var forget: Button = row.get_child(1)
	forget.pressed.emit()
	_check(shell._saved_hosts.list().is_empty(), "Forget removes the saved host")
	_check(states == [
		Shell.State.HOSTS, Shell.State.CONNECTING, Shell.State.HOSTS,
		Shell.State.CONNECTING, Shell.State.RUNNING, Shell.State.HOSTS,
		Shell.State.CONNECTING, Shell.State.RUNNING, Shell.State.HOSTS,
	], "host selection, cancellation and session endings emit the expected transitions")
	_finish()


func _test_debug_name() -> void:
	var settings := PlayerSettings.new()
	_check(settings.save_name("Saved player") == OK, "debug name fixture has saved settings")
	var before: PackedByteArray = FileAccess.get_file_as_bytes(PlayerSettings.PATH)
	var shell := ShellScene.instantiate() as Shell
	root.add_child(shell)
	var state: Shell.State = await shell.state_changed
	var api: RefCounted = shell._entry.get_meta("api") if state == Shell.State.RUNNING else null
	_check(api != null and api.player_name == "Offline player", "session receives the debug player name")
	_check(not before.is_empty() and FileAccess.get_file_as_bytes(PlayerSettings.PATH) == before,
		"debug player name leaves settings.json unchanged")


func _check(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("PASS  " + label)
	else:
		_failed += 1
		print("FAIL  " + label)


func _finish() -> void:
	print("Session flow cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))
