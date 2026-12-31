extends SceneTree
## Times the way back after a change of the picture's shape, against a local host that
## answers at once: from `ending` to the join, and from the join to the stream's description.

const Scene = preload("res://shell/session/entry.tscn")
const Entry = preload("res://shell/session/entry.gd")
const Fixtures = preload("res://session_transport_test.gd")
const CHANGES := 20


class Host extends "res://shell/session/host.gd":
	func create_view(connect_timeout_ms := 0) -> View:
		var made := super(connect_timeout_ms)
		var view := Fixtures.FakeView.new(made._receiver_args)
		made.free()
		return view


## Runs after every other node, so it sees the frame in which a join went out.
class Probe extends Node:
	signal done(passed: bool)

	var entry: Entry
	var samples := 0
	var _watched: Node
	var _picture_due := false
	var _ended_frame := -1
	var _ended_usec := 0
	var _join_frame := -1
	var _join_usec := 0

	func _init() -> void:
		process_priority = 1000

	func _process(_delta: float) -> void:
		if samples == CHANGES:
			return
		var attempt: Entry.Attempt = entry._attempt
		if attempt == null:
			return
		if attempt != _watched:
			_watched = attempt
			attempt.closed.connect(_closed)
			attempt.opening.connect(_opened)
			# On the way back control is hurried from the attempt's start, and not for the
			# first join. A join may have gone out within that same frame.
			var hurried: int = entry._host.polled._others.size()
			if hurried != (1 if _ended_frame >= 0 and not attempt._joined else 0):
				printerr("Control hurried wrongly: ", hurried)
				done.emit.call_deferred(false)
		if _picture_due:
			_picture_due = false
			# A headless run draws nothing: say that the first picture stands.
			attempt.displayed = true
			attempt.submitted.emit()
		var host: Entry.SessionHost = entry._host
		# Polled from the ending until the new picture, and not for the first join.
		if host.polled.eager != (_ended_frame >= 0 or (samples > 0 and _picture_due)) \
				or (host.polled.eager and not host.find_children("*", "HTTPRequest", false, false).is_empty()):
			printerr("Polled downloads at the wrong time")
			done.emit.call_deferred(false)
		if _ended_frame >= 0 and _join_frame < 0 and attempt._joined:
			_join_frame = Engine.get_process_frames()
			_join_usec = Time.get_ticks_usec()

	func _closed(reason: String, message: String) -> void:
		if samples == CHANGES:
			return
		if reason != "presentation" or entry._way.retained == null:
			printerr("Not a way back: ", reason, " ", message)
			done.emit.call_deferred(false)
			return
		_ended_frame = Engine.get_process_frames()
		_ended_usec = Time.get_ticks_usec()
		_join_frame = -1

	func _opened() -> void:
		if samples == CHANGES:
			return
		_picture_due = true
		if _ended_frame < 0:
			return
		print("RETURN %d %d %d %d" % [_join_frame - _ended_frame, _join_usec - _ended_usec,
				Engine.get_process_frames() - _join_frame, Time.get_ticks_usec() - _join_usec])
		_ended_frame = -1
		samples += 1
		if samples == CHANGES:
			done.emit.call_deferred(true)


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var origin: String = OS.get_cmdline_user_args()[0]
	var entry: Entry = Scene.instantiate()
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	var host := Host.new(origin)
	entry.add_child(host)
	entry._host = host
	entry._host_name = "Fixture"
	entry._hosts.dismiss()
	entry._hosts.settings.session_name = "Alex"
	entry._hosts.settings.auto_join = true
	entry._hosts.settings.extra_controls = true
	entry._hosts.settings.local_prediction = false
	entry._connecting.present("Fixture")
	var probe := Probe.new()
	probe.entry = entry
	root.add_child(probe)
	entry._fetch(host)
	var passed: bool = await probe.done
	# The probe and the attempt are still emitting.
	await process_frame
	probe.free()
	entry.return_to_hosts("")
	entry.free()
	quit(0 if passed else 1)
