extends SceneTree
## Prepare the installed shell before connecting to its own relay.

const Entry = preload("res://shell/session/entry.gd")
var entry: Entry
var reader := Thread.new()


func _initialize() -> void:
	_start.call_deferred()


func _start() -> void:
	entry = load("res://shell.tscn").instantiate()
	entry.announcements.port = 0
	root.add_child(entry)
	entry.session_ready.connect(_session)
	reader.start(_commands)
	print("SHARED_READY")


func _commands() -> void:
	while true:
		var command := OS.read_string_from_stdin()
		_command.call_deferred(command)
		if command in ["", "stop"]:
			return


func _command(command: String) -> void:
	match command:
		"join":
			entry._hosts.settings.session_name = "Alex"
			entry._hosts.settings.auto_join = true
			entry._hosts.settings.extra_controls = false
			entry._connect_host(OS.get_cmdline_user_args()[0], "Shared capture")
		"mark":
			print("SHARED_MARK ", Time.get_ticks_usec())
		"leave":
			entry._leave()
			await process_frame
			if entry._attempt == null and entry._host == null:
				print("SHARED_LEFT")
			else:
				push_error("Session did not close")
				quit(1)
		"freeze":
			entry._attempt.view.set_process(false)
			print("SHARED_FROZEN")
		"stop", "":
			reader.wait_to_finish()
			quit()


func _session(_host: Node, offer: Dictionary) -> void:
	if offer.selected != "C":
		push_error("Expected layer C")
		quit(1)
		return
	await entry._attempt.submitted
	print("SHARED_PLAYING ", entry._attempt.view._stream_id)
