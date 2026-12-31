extends SceneTree
## The server checks the actual joins. Count frames from the close to the
## next send here, so the measurement includes the control handshake.

const Entry = preload("res://shell/session/entry.gd")
var entry: Entry
var remaining: int


# Observe the core's join in the same frame the attempt sends it.
class Clock extends RefCounted:
	var core: RefCounted
	var start_frame := -1
	var start_usec: int

	func call_value(method: String, input: String) -> Dictionary:
		var reply: Dictionary = core.call(&"call_value", method, input)
		if start_frame >= 0:
			for effect: Dictionary in reply.get("effects", []):
				if effect.type == "send" and effect.message.type == "join":
					print("REJOIN ", Engine.get_process_frames() - start_frame, " ", Time.get_ticks_usec() - start_usec)
					start_frame = -1
		return reply


var clock := Clock.new()


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var args := OS.get_cmdline_user_args()
	if args[1] == "cancel":
		await cancellation(args[0])
		return
	remaining = int(args[2])
	connect_entry(args[0], args[1])


func connect_entry(origin: String, layer: String) -> void:
	entry = load("res://shell.tscn").instantiate()
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry._hosts.settings.session_name = "Alex"
	entry._hosts.settings.auto_join = true
	entry._hosts.settings.extra_controls = layer != "C"
	entry._hosts.settings.local_prediction = layer == "A"
	entry.session_ready.connect(func(host: Node, _offer: Dictionary) -> void:
		if clock.core == null:
			clock.core = host.core
			host.core = clock
		entry._attempt.closed.connect(closed))
	entry._connect_host(origin, "Fixture")


# The HTTPS server sends headers and only part of the body. It must see
# a disconnect without having to finish the response to unblock the app.
func cancellation(origin: String) -> void:
	for action: String in ["leave", "free", "suspend"]:
		connect_entry(origin, "C")
		var request := entry._host.find_children("*", "HTTPRequest", false, false).front() as HTTPRequest
		while is_instance_valid(request) and request.get_body_size() < 0:
			await process_frame
		if not is_instance_valid(request):
			printerr("No pending offer for ", action)
			quit(1)
			return
		print("Pending offer during ", action)
		match action:
			"leave":
				entry._leave()
				await process_frame
			"free":
				entry.free()
			"suspend":
				entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
				entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
				await entry.session_ready
				await process_frame
				if entry._attempt == null or entry._suspended:
					quit(1)
					return
				entry.free()
		await process_frame
		if is_instance_valid(request):
			printerr("Request survived ", action)
			quit(1)
			return
		if is_instance_valid(entry):
			entry.free()
	quit()


func closed(reason: String, message: String) -> void:
	if reason != "presentation":
		printerr("Unexpected close ", reason, " ", message)
		quit(1)
		return
	remaining -= 1
	if remaining == 0:
		quit()
		return
	clock.start_frame = Engine.get_process_frames()
	clock.start_usec = Time.get_ticks_usec()
