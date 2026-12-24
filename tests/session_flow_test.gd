extends SceneTree

const ShellScene = preload("res://shell.tscn")
const Shell = preload("res://shell.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const PackSettings = preload("res://shell/storage/pack_settings.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	_test.call_deferred()


func _test() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if "--test-lifecycle" in args:
		await _test_lifecycle(args[0].trim_prefix("--test-origin="))
		_finish()
		return
	if "--test-metrics-lifecycle" in args:
		await _test_metrics_lifecycle(args[0].trim_prefix("--test-origin="))
		_finish()
		return
	if "--test-debug-name" in args:
		await _test_debug_name()
		_finish()
		return
	var origin: String = args[0].trim_prefix("--test-origin=")
	var shell := ShellScene.instantiate() as Shell
	var states: Array[Shell.State] = []
	var keep_on: Array[bool] = []
	shell._set_keep_screen_on = func(on: bool) -> void: keep_on.append(on)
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
	_check(api.settings == {"music": true}, "session receives resolved pack defaults")
	_check(not keep_on.is_empty() and keep_on.back() == true, "the screen stays on by default during a session")
	api.set_keep_screen_on(false)
	_check(keep_on.back() == false, "the pack can switch keep-awake off during a session")
	api.set_keep_screen_on(true)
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
	_check(keep_on.back() == false, "leaving restores the screen timeout")
	_check(TrustStore.new().approve("another-publisher", "Another publisher", "a".repeat(64), origin) == OK,
		"writes a publisher approval for the back routing fixture")
	var open_packs: Button = hosts.get_node("%Packs")
	open_packs.pressed.emit()
	var packs: Control = shell.get_node("PacksScreen")
	_check(packs.visible and not hosts.visible and not hosts._discovery.is_processing(),
		"Packs opens from Hosts and stops discovery")
	var trusted: VBoxContainer = packs.get_node("%Trusted")
	var forget_publisher: Button = trusted.get_child(0).get_child(1)
	var approvals: Array[Dictionary] = TrustStore.new().approvals()
	forget_publisher.pressed.emit()
	var prompt: CanvasLayer = packs.get_node_or_null("ForgetPublisher")
	_check(prompt != null and prompt.visible, "Packs shows the publisher confirmation before Android back")
	shell.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	_check(prompt != null and not prompt.visible and packs.visible and TrustStore.new().approvals() == approvals,
		"Android back dismisses publisher confirmation and keeps Packs open and the approval")
	shell.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	_check(not packs.visible and hosts.visible, "a second Android back returns to Hosts")
	var keep_toggle: CheckButton = hosts.get_node("%KeepScreenOn")
	keep_toggle.button_pressed = false
	var settings := PlayerSettings.new()
	_check(not settings.keep_screen_on and settings.player_name == "Living room player",
		"the Hosts toggle saves the screen preference alongside the player name")
	_check(settings.moving_effects and settings.save_moving_effects(false) == OK, "effects move until switched off")
	settings = PlayerSettings.new()
	_check(not settings.moving_effects and not settings.keep_screen_on and settings.player_name == "Living room player",
		"the effects choice is kept beside the others")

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
	_check(keep_on.back() == false, "a new session applies the saved screen preference")
	var leave_dialog: CanvasLayer = shell.get_node("LeaveSession")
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
	_check(shell._state == Shell.State.HOSTS and status.is_visible_in_tree() and status.text == "You left the session.",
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


func _test_lifecycle(origin: String) -> void:
	var shell := ShellScene.instantiate() as Shell
	var states: Array[Shell.State] = []
	var keep_on: Array[bool] = []
	shell._set_keep_screen_on = func(on: bool) -> void: keep_on.append(on)
	shell.state_changed.connect(func(state: Shell.State) -> void: states.append(state))
	root.add_child(shell)
	var hosts: Control = shell.get_node("HostsScreen")
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	await process_frame
	_check(states == [Shell.State.HOSTS] and hosts.visible and hosts._discovery.is_processing(),
		"resume without a session leaves Hosts and discovery alone")

	hosts.host_selected.emit(origin, "Lifecycle fixture host")
	var state: Shell.State = await shell.state_changed
	_check(state == Shell.State.RUNNING and is_instance_valid(shell._entry), "lifecycle fixture starts a session")
	if shell._entry == null:
		return
	var first_id: int = shell._entry.get_instance_id()
	paused = true
	# SceneTree propagates application notifications from the root on Android.
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	var released: bool = shell._entry == null and not is_instance_id_valid(first_id)
	_check(released, "application pause frees the running pack entry synchronously")
	_check(not paused and not hosts.visible and not hosts._discovery.is_processing() and keep_on.back() == false,
		"application pause restores display timeout without opening Hosts")
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	if not released:
		_check(false, "resume starts Connecting directly")
		_check(false, "resume creates a new same-SHA session for the original origin without relaunching")
		return
	state = await shell.state_changed
	_check(state == Shell.State.CONNECTING and not hosts.visible,
		"resume starts Connecting directly")
	state = await shell.state_changed
	var entry: Node = shell._entry
	var api: RefCounted = entry.get_meta("api") if entry != null else null
	_check(state == Shell.State.RUNNING and entry != null and entry.get_instance_id() != first_id
		and api.host_origin == origin and not OS.is_restart_on_exit_set(),
		"resume creates a new same-SHA session for the original origin without relaunching")
	_check(keep_on.back() == true, "the resumed session reapplies keep-awake")
	if api == null:
		return
	api.leave("lifecycle fixture finished")
	await shell.state_changed
	var transition_count: int = states.size()
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	await process_frame
	_check(shell._state == Shell.State.HOSTS and states.size() == transition_count,
		"resume after leaving a session stays on Hosts")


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


func _test_metrics_lifecycle(origin: String) -> void:
	var shell := ShellScene.instantiate() as Shell
	root.add_child(shell)
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	var hosts: Control = shell.get_node("HostsScreen")
	hosts.host_selected.emit(origin, "Metrics fixture host")
	var state: Shell.State = await shell.state_changed
	var api: RefCounted = shell._entry.get_meta("api") if state == Shell.State.RUNNING else null
	_check(api != null and api.core_api == 2 and _metrics_inactive(api),
		"negotiated v2 entry starts without metrics buffers or timer")
	if api == null or api.core_api != 2:
		return
	var runs: Array[int] = []
	api.metrics_changed.connect(func(run: int) -> void: runs.append(run))
	var surface := Control.new()
	shell._entry.add_child(surface)
	var id: int = api.subscribe_metrics(surface, func(_snapshot: Dictionary) -> void: pass)
	await process_frame
	_check(id > 0 and runs == [1] and api._metrics_timer != null,
		"visible surface in mounted entry starts a timer")
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	_check(runs == [1, 0] and _metrics_inactive(api) and shell._state == Shell.State.RUNNING,
		"application focus loss stops metrics while retaining the entry")
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	await process_frame
	_check(runs == [1, 0, 2] and api._metrics_timer != null, "application focus return starts a fresh run")
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	_check(runs == [1, 0, 2, 0] and shell._state == Shell.State.SUSPENDED
		and shell._entry == null and _metrics_inactive(api) and api._metrics_subscribers.is_empty(),
		"application pause closes the metrics run and releases the entry")
	root.propagate_notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	state = await shell.state_changed
	_check(state == Shell.State.CONNECTING, "resume reconnects the metrics fixture")
	state = await shell.state_changed
	var resumed: RefCounted = shell._entry.get_meta("api") if state == Shell.State.RUNNING else null
	_check(resumed != null and resumed != api and _metrics_inactive(api) and _metrics_inactive(resumed),
		"replacement session has fresh metrics state and the original stays inactive")
	if resumed == null:
		return
	runs.clear()
	resumed.metrics_changed.connect(func(run: int) -> void: runs.append(run))
	var replacement := Control.new()
	shell._entry.add_child(replacement)
	resumed.subscribe_metrics(replacement, func(_snapshot: Dictionary) -> void: pass)
	await process_frame
	shell._leave_by_user()
	_check(shell._state == Shell.State.HOSTS and runs == [1, 0] and _metrics_inactive(resumed)
		and resumed._metrics_subscribers.is_empty(), "shell Leave stops metrics before detaching the entry")


func _metrics_inactive(api: RefCounted) -> bool:
	var footprint: Dictionary = PackSettings._call(api._pack_settings.core, "footprint", {})
	return api._metrics_run == 0 and api._metrics_timer == null and footprint.get("ok", false) \
		and footprint.buffers == 0 and footprint.retained == 0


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
