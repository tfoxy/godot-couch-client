extends SceneTree
## WebTransport in a session: what is asked for, the first connection, the way back to
## the relay and the words. The receiver's client and the name lookup are stand-ins. The
## core, the profile, the control socket and the app's screens are the real ones, and
## the adapter library is installed, as in a build.

const Scene = preload("res://shell/session/entry.tscn")
const Entry = preload("res://shell/session/entry.gd")
const WebTransport = preload("res://shell/session/web_transport.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")
const SIZES: Array[Vector2i] = [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]
const ROUTE := "00112233445566778899aabbccddeeff"
const PREFIX := "027b45f13d8f0271ca76ac8d98eca554"
const HTTP := "http://192.168.1.5:13337"
const HTTPS := "https://192.168.1.5:13337"
const NAMED := "https://studio.example:13337"
const UNENCRYPTED := "Unencrypted local connection"
const UNVERIFIED := "The picture and files are encrypted, but the host is not verified. Controls, names and settings are not encrypted."
const TARGET := {"handle": "a", "generation": 1, "parent": null, "instanceId": "9007199254740993",
	"group": "group", "flags": 15, "order": 0, "bits": 0, "bounds": [0, 0, 100, 100],
	"pose": [1, 0, 0, 1, 0, 0], "focus": [0, 0], "lift": [0, -12]}

var passed := 0
var failed := 0
var server := Server.new()
var entry: Entry
var host: FixtureHost
var lookup: Lookup


## The host's end of the control socket.
class Server:
	var listener := TCPServer.new()
	var peer: WebSocketPeer
	var messages: Array = []
	var connections := 0

	func poll() -> void:
		if listener.is_connection_available():
			peer = WebSocketPeer.new()
			peer.accept_stream(listener.take_connection())
			connections += 1
		if peer == null:
			return
		peer.poll()
		while peer.get_available_packet_count() > 0:
			messages.append(JSON.parse_string(peer.get_packet().get_string_from_utf8()))

	func sent(type: String) -> Array:
		return messages.filter(func(message: Dictionary) -> bool: return message.type == type)

	func send(record: Dictionary) -> void:
		record.viewGeneration = int(sent("join")[-1].viewGeneration)
		peer.send_text(JSON.stringify(record))

	func reset() -> void:
		if peer != null:
			peer.close()
		peer = null
		messages = []
		connections = 0


class Client extends RsLiveClient:
	var log: Array[String]
	var descriptors: Array[Dictionary] = []
	var refuses := false
	var peer_code := -1
	var peer_reason := ""
	## Called once, at the first close().
	var on_close := Callable()

	func connect_descriptor(d: Dictionary) -> Error:
		log.append("connect")
		descriptors.append(d.duplicate(true))
		return ERR_CANT_CONNECT if refuses else OK

	## As the receiver's client records how its connect ended.
	func answer(outcome: String) -> void:
		_connect_outcome = outcome

	func close_code() -> int:
		return peer_code

	func close_reason() -> String:
		return peer_reason

	func close(_code: int, _reason: String) -> void:
		log.append("close")
		var heard := on_close
		on_close = Callable()
		if heard.is_valid():
			heard.call()


class FakeView extends "res://shell/session/view.gd":
	var log: Array[String] = []
	var options: Dictionary
	var picture := {}
	var rows := []
	## Whether a profile was on the view when it first could have drawn.
	var attached_first: Variant = null

	func _init(args: Dictionary[String, String]) -> void:
		super(args)
		options = args
		var client := Client.new()
		client.log = log
		_client = client

	func _ready() -> void:
		pass

	func _process(_delta: float) -> void:
		if attached_first == null and _client.connect_outcome == "open":
			attached_first = attached()

	func _exit_tree() -> void:
		pass

	func stub() -> Client:
		return _client as Client

	func attached() -> bool:
		return not movement_applied.get_connections().is_empty()

	## What the receiver does when its connect ends without a picture.
	func give_up(outcome: String) -> void:
		stub().answer(outcome)
		finished.emit(3)

	func enable_movement() -> void:
		log.append("movement")

	func movement_picture() -> Dictionary:
		return picture

	func movement_roots(ids: Array) -> Array:
		return ids.map(func(id: String) -> Dictionary:
			return {"instanceId": id, "root": "r" + id, "itemGeneration": 1})

	func movement_poses(ids: Array) -> Array:
		return movement_roots(ids).map(func(row: Dictionary) -> Dictionary:
			return row.merged({"pose": [1, 0, 0, 1, 0, 0]}))

	func movement_bounds(ids: Array) -> Array:
		return movement_roots(ids).map(func(row: Dictionary) -> Dictionary:
			return row.merged({"bounds": [0, 0, 20, 20]}))

	func movement_apply(_frame: int, table: Array) -> bool:
		rows = table
		return true

	func movement_pick(at: Vector2, _handle: String = "") -> Dictionary:
		if rows.is_empty() or (int(rows[0].flags) & 2) == 0:
			return {}
		var local := at - Vector2(rows[0].drawn[4], rows[0].drawn[5])
		return {"handle": "a", "drawn": [at.x, at.y], "local": [local.x, local.y], "mapped": [local.x, local.y]}

	func movement_clear() -> void:
		rows = []


class FixtureHost extends "res://shell/session/host.gd":
	const PROFILE := '{"schema":1,"settings":[],"presets":[],"actions":[],"seats":[],"gestures":{"peek":true,"drag":true,"scroll":true}}'
	# One fixed memory page and a step function that returns zero.
	const MODULE := "0061736d0100000001060160017f017f03020100050401010101071102066d656d6f72790200047374657000000a0601040041000b"
	var port := 0
	var offers_web_transport := true
	var installed: Array
	var requests: Array[String] = []
	var views: Array[FakeView] = []
	var refuses_direct := false
	## With `real`, the receivers themselves, kept here.
	var real := false
	var receivers: Array[View] = []

	func control_url() -> String:
		return "ws://127.0.0.1:%d" % port

	func start(wanted: Array = ["stream"], preference: String = "C", current := Callable()) -> Dictionary:
		installed = wanted.duplicate()
		return await super.start(wanted, preference, current)

	func create_view(connect_timeout_ms := 0) -> View:
		var made := super(connect_timeout_ms)
		if real:
			receivers.append(made)
			return made
		var view := FakeView.new(made._receiver_args)
		view.stub().refuses = refuses_direct and connect_timeout_ms > 0
		made.free()
		views.append(view)
		return view

	func _read(kind: String, _limit: int, _query := "") -> Dictionary:
		requests.append(kind)
		var guest := MODULE.hex_decode()
		if kind == "profile":
			return {"bytes": PROFILE.to_utf8_buffer()}
		if kind == "predictor":
			return {"bytes": guest}
		var digest := HashingContext.new()
		digest.start(HashingContext.HASH_SHA256)
		digest.update(guest)
		var offer := {"sessionVersion": 1, "minor": 1, "gameId": "fixture", "streamVersions": [24],
			"autoSeat": true, "hostLobby": false, "layers": [
				{"layer": "C", "features": [{"id": "view", "label": "Live view"}],
					"fallback": "Live view required", "requires": ["stream"]},
				{"layer": "B", "features": [{"id": "controls", "label": "Extra controls"}],
					"fallback": "Live view only", "requires": ["profile", "movement"],
					"schema": 1, "bytes": PROFILE.length(), "sha256": PROFILE.sha256_text()},
				{"layer": "A", "features": [{"id": "local", "label": "Local aiming"}],
					"fallback": "Extra controls only", "requires": ["prediction"],
					"abi": 1, "bytes": guest.size(), "sha256": digest.finish().hex_encode()},
			]}
		if offers_web_transport:
			offer.webTransport = true
		return {"bytes": JSON.stringify(offer).to_utf8_buffer()}


class Lookup extends "res://shell/session/web_transport.gd":
	var delay_ms := 0
	var address := "192.168.7.7"
	var asked: Array[String] = []
	var erased := 0
	var abandoned := 0
	var _since := 0

	func _resolve(name: String) -> int:
		asked.append(name)
		_since = Time.get_ticks_msec()
		return 0

	func _answer(_item: int) -> Array:
		return [] if Time.get_ticks_msec() - _since < delay_ms else [address]

	func _erase(_item: int) -> void:
		erased += 1

	func _abandon(_item: int) -> void:
		abandoned += 1


## Predicts nothing, and counts the snapshots it is given.
class Runner extends "res://shell/session/predictor.gd":
	var snapshots := 0

	func _init() -> void:
		_started = true

	func submit(_inputs: Array) -> bool:
		snapshots += 1
		return true

	func poll(_current: Variant = null) -> Dictionary:
		return {}

	func stop() -> void:
		pass


## Puts a fork's code where the app looks for it: the recording one, or `source`.
static func install_extension(source := "") -> void:
	remove_extension()
	DirAccess.make_dir_recursive_absolute(Entry.EXTENSION.get_base_dir())
	var file := FileAccess.open(Entry.EXTENSION, FileAccess.WRITE)
	file.store_string(source if not source.is_empty() \
		else FileAccess.get_file_as_string("res://extension_fixture.gd"))


## Godot keeps a loaded script by its path, so the path is taken from it too. A fork's own
## file was staged here, and earlier cases may have loaded it.
static func remove_extension() -> void:
	if ResourceLoader.has_cached(Entry.EXTENSION):
		(load(Entry.EXTENSION) as Resource).resource_path = ""
	if FileAccess.file_exists(Entry.EXTENSION):
		DirAccess.remove_absolute(Entry.EXTENSION)


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func frames(count := 3) -> void:
	for i: int in count:
		await process_frame


func until(condition: Callable, label: String, limit := 5000) -> bool:
	var end := Time.get_ticks_msec() + limit
	while not condition.call():
		if Time.get_ticks_msec() > end:
			check(false, "timed out: " + label)
			return false
		await process_frame
	return true


## Fetches the offer, joins `layer` and takes the seat.
func join(origin: String, layer := "B", offers := true) -> void:
	server.reset()
	entry = Scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	host = FixtureHost.new(origin)
	host.port = server.listener.get_local_port()
	host.offers_web_transport = offers
	entry.add_child(host)
	entry._host = host
	entry._host_name = "Fixture"
	entry._hosts.dismiss()
	entry._warn(WebTransport.remembered(host.origin))
	entry._connecting.present("Fixture")
	await choose(layer)


func choose(layer: String) -> void:
	entry._hosts.settings.session_name = "Alex"
	entry._hosts.settings.auto_join = true
	entry._hosts.settings.extra_controls = layer != "C"
	entry._hosts.settings.local_prediction = layer == "A"
	await entry._fetch(host)
	var joins := server.sent("join").size()
	await until(func() -> bool: return server.sent("join").size() > joins, "join of " + host.origin)
	server.send({"type": "seat", "seatId": "01"})
	lookup = Lookup.new()
	lookup.note = entry._attempt.transport.note
	entry._attempt.transport = lookup


func descriptor(port: int) -> Dictionary:
	var base := "/render-stream/" + ROUTE
	var value := {"url": base + "/ws", "resourceBase": base, "token": "cd".repeat(32), "protocol": 24,
		"presentation": [1280, 720]}
	if port > 0:
		value.webTransport = {"port": port, "certificateHashes": ["ab".repeat(32)]}
	return value


## Sends the stream. With `port` 0 the descriptor has no WebTransport endpoint.
func stream(port := 13337, wait := true) -> void:
	server.send({"type": "stream", "descriptor": descriptor(port), "presentationRevision": 5})
	if wait:
		await until(func() -> bool: return not host.views.is_empty(), "a receiver")
		await frames()


func leave() -> void:
	entry.return_to_hosts("")
	await frames()
	entry.free()
	server.reset()


## Whether the attempt with this instance ID has gone.
func replaced(id: int) -> bool:
	return entry._attempt == null or entry._attempt.get_instance_id() != id


func warning() -> String:
	var label := entry.get_node("%ConnectingWarning") as Label
	return label.text if label.visible else ""


func over_relay(view: FakeView, label: String) -> void:
	var client := view.stub()
	var wanted := host.origin.replace("http", "ws") + "/render-stream/" + ROUTE + "/ws"
	check(not client.use_web_transport and client.descriptors.size() == 1
		and client.descriptors[0].url == wanted and not client.descriptors[0].has("webTransport")
		and client.descriptors[0].resourceBase == host.origin + "/render-stream/" + ROUTE
		and not view.options.has("RS_RECEIVER_CONNECT_TIMEOUT"),
		"%s plays over the relay: %s" % [label, client.descriptors])


func over_web_transport(view: FakeView, address: String, port: int, label: String) -> void:
	var client := view.stub()
	check(client.use_web_transport and client.descriptors.size() == 1, "%s asks over WebTransport" % label)
	var sent: Dictionary = client.descriptors[0]
	check(sent.webTransport == {"url": "https://%s:%d/render-stream" % [address, port],
		"certificateHashes": ["ab".repeat(32)]}, "%s endpoint: %s" % [label, sent.webTransport])
	check(sent.resourceBase == host.origin + "/render-stream/" + ROUTE, "%s resources stay the relay's" % label)
	check(client.connection_id_prefix == PREFIX, "%s prefix: %s" % [label, client.connection_id_prefix])
	check(view.options.get("RS_RECEIVER_CONNECT_TIMEOUT") == str(client.connect_timeout_ms)
		and client.connect_timeout_ms > 0 and client.connect_timeout_ms <= 3000,
		"%s one time limit: %s and %d" % [label, view.options.get("RS_RECEIVER_CONNECT_TIMEOUT"), client.connect_timeout_ms])


## The first scenario: nothing has loaded the adapter library yet.
func first_join() -> void:
	check(not ClassDB.class_exists(&"RsWebTransport"), "a fresh process has not loaded the adapter")
	await join(HTTPS, "B")
	check("webTransport" in host.installed, "the first join lists WebTransport: %s" % [host.installed])
	check(server.sent("join")[0].get("webTransport") == true, "and asks for it: %s" % [server.sent("join")])
	check(PREFIX == WebTransport.prefix_of(ROUTE), "the prefix vector: %s" % WebTransport.prefix_of(ROUTE))
	await leave()


func not_asking() -> void:
	OS.set_environment("COUCHCLIENT_WEBTRANSPORT", "0")
	check(not WebTransport.asks(HTTPS), "turned off by the environment")
	await join(HTTPS)
	check("webTransport" not in host.installed and not server.sent("join")[0].has("webTransport"),
		"turned off, the join does not ask: %s" % [host.installed])
	await stream()
	over_relay(host.views[0], "turned off")
	check(warning().is_empty() and entry._attempt.transport.note.is_empty(), "with no note")
	await leave()
	OS.unset_environment("COUCHCLIENT_WEBTRANSPORT")
	WebTransport.adapter_class = &"NoSuchAdapterClass"
	check(not WebTransport.asks(HTTPS), "an adapter without the class")
	WebTransport.adapter_class = &"RsWebTransport"
	await join(HTTPS, "B", false)
	check(not server.sent("join")[0].has("webTransport"), "a host that offers nothing is not asked")
	await stream(0)
	over_relay(host.views[0], "nothing offered")
	check(entry._attempt.transport.note.is_empty() and warning().is_empty(), "no note without an offer")
	await leave()
	await join(HTTPS)
	await stream(0)
	over_relay(host.views[0], "a descriptor without an endpoint")
	check(entry._attempt.transport.note.is_empty() and WebTransport.asks(HTTPS), "no note and nothing remembered")
	await leave()


## One pair of calls for the picture, which a change to the relay keeps.
func extension() -> void:
	install_extension()
	await join(HTTPS)
	var calls: Array = entry._extension.calls
	await stream()
	var picture := entry._attempt.image.get_instance_id()
	check(calls == [["started", picture]], "the picture starts once: %s" % [calls])
	host.views[0].give_up("failed")
	await until(func() -> bool: return host.views.size() == 2, "the relay beside an extension")
	await frames()
	check(entry._attempt.image.get_instance_id() == picture and calls.size() == 1,
		"the relay keeps the picture: %s" % [calls])
	await leave()
	check(calls == [["started", picture], ["ended", picture]], "leaving ends it once: %s" % [calls])
	WebTransport._failed.clear()
	remove_extension()
	check(not ResourceLoader.exists(Entry.EXTENSION), "the other cases run without an extension")


func open_words() -> void:
	for variant: Array in [
			[HTTPS, 13337, []],
			[HTTPS, 13338, ["This game also uses UDP port 13338."]],
			[HTTP, 13337, [UNVERIFIED]],
			[HTTP, 13338, [UNVERIFIED, "This game also uses UDP port 13338."]]]:
		var origin: String = variant[0]
		var port: int = variant[1]
		var note := " ".join(PackedStringArray(variant[2]))
		var at := "open %s port %d" % [origin, port]
		await join(origin)
		await stream(port)
		var view := host.views[0]
		over_web_transport(view, "192.168.1.5", port, at)
		check(entry._attempt.transport.note.is_empty(), "%s: no words before it opens" % at)
		view.stub().answer("open")
		await frames()
		check(entry._attempt.transport.note == note, "%s words: %s" % [at, entry._attempt.transport.note])
		var lines := PackedStringArray()
		if origin == HTTP:
			lines.append(UNENCRYPTED)
		if not note.is_empty():
			lines.append(note)
		check(warning() == "\n".join(lines), "%s connecting view: %s" % [at, warning()])
		var panel := entry._panel
		panel.open(entry._attempt)
		var line := panel.get_node("%Transport") as Label
		check(line.visible == (not note.is_empty()) and (note.is_empty() or line.text == note),
			"%s settings panel: %s" % [at, line.text])
		panel.close()
		check(host.views.size() == 1 and server.sent("join").size() == 1, "%s one receiver" % at)
		await leave()
		check(WebTransport.asks(origin), "%s is not remembered as failed" % at)


func missed_words() -> void:
	var cases := [
		[HTTP, "no_answer", "UDP port 13338 did not answer. Using the unencrypted connection."],
		[HTTPS, "no_answer", "UDP port 13338 did not answer. Using the host's HTTPS connection."],
		[HTTP, "failed", "The connection on UDP port 13338 failed. Using the unencrypted connection."],
		[HTTPS, "failed", "The connection on UDP port 13338 failed. Using the host's HTTPS connection."],
		[HTTPS, "refused", "The connection on UDP port 13338 failed. Using the host's HTTPS connection."],
	]
	for variant: Array in cases:
		var origin: String = variant[0]
		var outcome: String = variant[1]
		var note: String = variant[2]
		var at := "%s %s" % [outcome, origin]
		WebTransport._failed.clear()
		await join(origin)
		host.refuses_direct = outcome == "refused"
		await stream(13338)
		if outcome != "refused":
			host.views[0].give_up(outcome)
		await until(func() -> bool: return host.views.size() == 2, at + " second receiver")
		await frames()
		over_relay(host.views[1], at)
		var attempt := entry._attempt
		check(attempt != null and attempt.transport.note == note, "%s words: %s" % [at, attempt.transport.note])
		var expected := note if origin == HTTPS else UNENCRYPTED + "\n" + note
		check(warning() == expected, "%s connecting view: %s" % [at, warning()])
		check(server.connections == 1 and server.sent("join").size() == 1, "%s one join: %s" % [at, server.messages])
		entry._panel.open(attempt)
		check((entry._panel.get_node("%Transport") as Label).text == note, "%s settings panel" % at)
		entry._panel.close()
		# The relay's own end is an ordinary lost stream.
		var views := host.views
		var first := attempt.get_instance_id()
		entry._playing = true
		views[1].finished.emit(3)
		await until(func() -> bool: return replaced(first), at + " relay lost")
		# The reconnect runs on a timer, which must fire before the screen is freed.
		await create_timer(0.6).timeout
		check(views.size() == 2, "%s no third receiver" % at)
		await leave()
		check(not WebTransport.asks(origin) and WebTransport.remembered(origin) == note, "%s remembered" % at)
		# Joining that host again neither asks nor forgets what happened.
		await join(origin)
		check("webTransport" not in host.installed and not server.sent("join")[0].has("webTransport"),
			"%s not asked again" % at)
		check(warning() == expected, "%s the note stays in the connecting view: %s" % [at, warning()])
		await stream(0)
		over_relay(host.views[0], at + " again")
		entry._panel.open(entry._attempt)
		check((entry._panel.get_node("%Transport") as Label).text == note, "%s the note stays in the panel" % at)
		entry._panel.close()
		await leave()
		check(WebTransport.asks("https://other.example:443"), "%s only that origin is remembered" % at)
	WebTransport._failed.clear()


## The note is there before the offer is: a closed port refuses the request at once.
func remembered_while_connecting() -> void:
	var origin := "http://127.0.0.1:1"
	var note := "UDP port 13338 did not answer. Using the unencrypted connection."
	WebTransport._failed[origin] = note
	entry = Scene.instantiate() as Entry
	entry.announcements.port = 0
	entry.get_node("HostsScreen")._discovery.targets = []
	root.add_child(entry)
	entry._connect_host(origin, "Fixture")
	check(warning() == UNENCRYPTED + "\n" + note, "the note shows while connecting: %s" % warning())
	await until(func() -> bool: return entry._host == null, "the request is refused")
	await frames()
	entry.free()
	WebTransport._failed.clear()


## Once open, a lost connection is today's reconnect, however soon it is lost.
func lost_after_open() -> void:
	for seen: bool in [true, false]:
		var at := "lost after open" + ("" if seen else ", before a frame")
		await join(HTTPS)
		await stream()
		var view := host.views[0]
		view.stub().answer("open")
		if seen:
			await frames()
		entry._playing = true
		var first := entry._attempt.get_instance_id()
		view.finished.emit(3)
		await until(func() -> bool: return host.requests.count("offer") == 2, at + " reconnect")
		check(host.views.size() == 1 and WebTransport.asks(HTTPS) and replaced(first),
			"%s reconnects without the relay" % at)
		await leave()


## Leaving, pausing and a lost control connection end the attempt, with no relay.
func ended_while_connecting() -> void:
	for way: String in ["leave", "pause", "control lost", "bad record"]:
		await join(HTTPS)
		await stream()
		var views := host.views
		var view := views[0]
		var first := entry._attempt.get_instance_id()
		# What held as the stream closed: control open, and no `leave` at the host yet.
		var order := []
		var attempt := entry._attempt
		view.stub().on_close = func() -> void:
			server.poll()
			order.append([attempt._peer.get_ready_state() == WebSocketPeer.STATE_OPEN,
				server.sent("leave").is_empty()])
		match way:
			"leave": entry._leave()
			"pause": entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
			"control lost": server.peer.close()
			# The core ends the attempt on a record it cannot read.
			"bad record": server.send({"type": "stream"})
		await until(func() -> bool: return replaced(first), way + " ends the attempt")
		# A receiver that gives up late starts nothing.
		if is_instance_valid(view):
			view.give_up("no_answer")
		await frames()
		check(views.size() == 1 and WebTransport.asks(HTTPS), "%s: no relay, nothing remembered" % way)
		# A host that forwards WebTransport may stop as soon as it hears the session end.
		if way != "control lost":
			check(order == [[true, true]], "%s: the stream closes before the host hears: %s" % [way, order])
		if way == "pause":
			server.messages = []
			entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
			await until(func() -> bool: return server.sent("join").size() == 1, "resume joins")
			check(server.sent("join")[0].get("webTransport") == true, "resume asks again")
		await leave()


func access_while_connecting() -> void:
	for outcome: String in ["open", "no_answer"]:
		WebTransport._failed.clear()
		await join(HTTPS)
		server.send({"type": "access", "allowed": true})
		await stream()
		var attempt := entry._attempt
		for allowed: bool in [false, true]:
			server.send({"type": "access", "allowed": allowed})
			await until(func() -> bool: return attempt.allowed == allowed, "access %s" % allowed)
		check(entry._attempt == attempt and host.views.size() == 1 and attempt.transport.waiting,
			"access lost and regained leaves the connect running")
		if outcome == "open":
			host.views[0].stub().answer("open")
			await frames()
			check(host.views.size() == 1 and host.views[0].attached() and attempt.profile._allowed,
				"then it opens and plays with control")
		else:
			host.views[0].give_up(outcome)
			await until(func() -> bool: return host.views.size() == 2, "access fallback")
			await frames()
			over_relay(host.views[1], "access regained")
			check(host.views[1].attached() and attempt.profile._allowed, "then it falls back and plays with control")
		check(server.sent("join").size() == 1, "%s one join" % outcome)
		await leave()
	# Lost and not given back: viewing goes on.
	# Control lost and the connect given up, both seen in one frame.
	WebTransport._failed.clear()
	for name_pending: bool in [true, false]:
		await join(NAMED if name_pending else HTTPS)
		lookup.delay_ms = 100000
		await stream(13337, not name_pending)
		if name_pending:
			await until(func() -> bool: return not lookup.asked.is_empty(), "a pending lookup")
		var views := host.views
		var attempt := entry._attempt
		var first := attempt.get_instance_id()
		attempt.set_process(false)
		server.peer.close()
		await until(func() -> bool:
			attempt._peer.poll()
			return attempt._peer.get_ready_state() == WebSocketPeer.STATE_CLOSED, "control closes")
		if name_pending:
			attempt.transport._until = 0
			attempt.set_process(true)
		else:
			views[0].give_up("no_answer")
		await until(func() -> bool: return replaced(first), "the attempt ends")
		await frames()
		check(views.size() == int(not name_pending) and WebTransport._failed.is_empty(),
			"a connect given up as control is lost, lookup pending %s: no relay, nothing remembered" % name_pending)
		await leave()
	WebTransport._failed.clear()
	await join(HTTPS)
	server.send({"type": "access", "allowed": true})
	await stream()
	server.send({"type": "access", "allowed": false})
	await until(func() -> bool: return not entry._attempt.allowed, "access revoked")
	host.views[0].give_up("failed")
	await until(func() -> bool: return host.views.size() == 2, "fallback without control")
	await frames()
	over_relay(host.views[1], "without control")
	await leave()
	WebTransport._failed.clear()


func name_lookup() -> void:
	await join(NAMED)
	lookup.delay_ms = 1200
	await stream(13337, false)
	await frames(10)
	check(host.views.is_empty() and lookup.asked == ["studio.example"], "the frame goes on during a lookup")
	await until(func() -> bool: return not host.views.is_empty(), "the slow lookup ends")
	await frames()
	over_web_transport(host.views[0], "192.168.7.7", 13337, "a joined name")
	var left: int = host.views[0].stub().connect_timeout_ms
	check(left <= 1800 and left > 500, "the lookup's time comes off the limit: %d" % left)
	host.views[0].stub().answer("open")
	await frames()
	check(entry._attempt.transport.note.is_empty() and lookup.erased == 1, "the lookup is released")
	await leave()
	for variant: Array in [["never answers", 100000, "192.168.7.7", 3000], ["has no address", 0, "", 0]]:
		WebTransport._failed.clear()
		await join(NAMED)
		lookup.delay_ms = variant[1]
		lookup.address = variant[2]
		var started := Time.get_ticks_msec()
		await stream(13337, false)
		await until(func() -> bool: return not host.views.is_empty(), variant[0])
		var took := Time.get_ticks_msec() - started
		await frames()
		check(took >= variant[3] - 100 and took < variant[3] + 1500, "a lookup that %s takes %d ms" % [variant[0], took])
		over_relay(host.views[0], "a lookup that " + variant[0])
		check(entry._attempt.transport.note == "The connection on UDP port 13337 failed. Using the host's HTTPS connection."
			and host.views.size() == 1 and lookup.erased + lookup.abandoned == 1
			and lookup.abandoned == int(variant[1] > 0) and not WebTransport.asks(NAMED),
			"a lookup that %s counts as failed" % variant[0])
		await leave()
	# IPv4 only, and nothing but the joined host.
	WebTransport._failed.clear()
	await join("https://[::1]:13337")
	await stream()
	over_relay(host.views[0], "an IPv6 address")
	check(lookup.asked.is_empty() and not WebTransport.asks("https://[::1]:13337"), "no lookup for it")
	await leave()
	WebTransport._failed.clear()
	# The engine's own slot of an abandoned lookup is freed once it has ended.
	var slot := IP.resolve_hostname_queue_item("localhost", IP.TYPE_IPV4)
	WebTransport._abandoned = [slot]
	await until(func() -> bool: return IP.get_resolve_item_status(slot) != IP.RESOLVER_STATUS_WAITING, "it ends")
	WebTransport.asks(NAMED)
	check(WebTransport._abandoned.is_empty(), "an abandoned lookup is freed at the next join")
	# Leaving gives up a lookup.
	await join(NAMED)
	lookup.delay_ms = 100000
	await stream(13337, false)
	await until(func() -> bool: return not lookup.asked.is_empty(), "a lookup starts")
	var views := host.views
	entry._leave()
	await frames()
	check(lookup.abandoned == 1 and lookup.erased == 0 and views.is_empty() and WebTransport.asks(NAMED),
		"leaving during a lookup: no relay, nothing remembered")
	await leave()


## The engine's resolver, on a name every machine has.
func real_lookup() -> void:
	await join("https://localhost:13337")
	entry._attempt.transport = WebTransport.new()
	await stream()
	over_web_transport(host.views[0], "127.0.0.1", 13337, "localhost")
	await leave()


## The receiver itself takes the endpoint, and gives up on a port nothing listens on.
func real_receiver() -> void:
	WebTransport._failed.clear()
	var origin := "http://127.0.0.1:%d" % closed_port()
	var port := closed_port()
	await join(origin)
	host.real = true
	entry._attempt.transport = WebTransport.new()
	var attempt := entry._attempt
	var views := host.receivers
	var started := Time.get_ticks_msec()
	await stream(port, false)
	await until(func() -> bool: return views.size() == 1, "the receiver")
	var first := views[0]
	check(first.live_client().use_web_transport and first.live_client().connect_outcome == ""
		and attempt.transport.waiting, "the receiver is connecting: %s" % first.live_client().last_error)
	await until(func() -> bool: return views.size() == 2, "the receiver gives up", 8000)
	var took := Time.get_ticks_msec() - started
	check(took >= 2800 and took < 4500, "after 3 s: %d ms" % took)
	check(attempt.transport.note == "UDP port %d did not answer. Using the unencrypted connection." % port,
		"and says so: %s" % attempt.transport.note)
	var relay := views[1].live_client()
	check(not relay.use_web_transport and relay.url == "ws://" + origin.get_slice("://", 1)
		+ "/render-stream/" + ROUTE + "/ws", "then connects to the relay: %s" % relay.url)
	var id := attempt.get_instance_id()
	await until(func() -> bool: return replaced(id), "the closed relay ends the attempt", 15000)
	check(views.size() == 2 and server.sent("join").size() == 1, "one join and two receivers")
	await leave()
	WebTransport._failed.clear()


## A port that was free a moment ago, for both TCP and UDP.
func closed_port() -> int:
	var probe := TCPServer.new()
	probe.listen(0, "127.0.0.1")
	var port := probe.get_local_port()
	probe.stop()
	return port


func time_limits() -> void:
	await join(HTTPS)
	var attempt := entry._attempt
	check(attempt._deadline == attempt._started + 30000, "a silent host has 30 s")
	# A host that answered may take longer than that to start this player's game.
	attempt._started -= 40000
	attempt._deadline = Time.get_ticks_msec() + 300
	server.send({"type": "progress", "text": "Joining"})
	await create_timer(0.6).timeout
	check(entry._attempt == attempt and not attempt._done, "a host that answered is waited for")
	check(attempt._deadline == attempt._started + 120000, "for 120 s from the start")
	# However long that took, the picture gets its own time, over WebTransport.
	attempt._deadline = Time.get_ticks_msec() + 2000
	await stream()
	over_web_transport(host.views[0], "192.168.1.5", 13337, "a stream described late")
	check(absi(attempt._deadline - Time.get_ticks_msec() - 30000) < 2000, "30 s for the first picture")
	var limit := attempt._deadline
	server.send({"type": "progress", "text": "Joining"})
	await frames()
	check(attempt._deadline == limit, "progress after the stream changes no limit")
	var id := attempt.get_instance_id()
	attempt._deadline = Time.get_ticks_msec() - 1
	await until(func() -> bool: return replaced(id), "no picture in time ends the attempt")
	await leave()


## Layer A, through a fallback and through an open connection.
func prediction() -> void:
	for outcome: String in ["no_answer", "open"]:
		WebTransport._failed.clear()
		var at := "layer A " + outcome
		await join(HTTPS, "A")
		check(server.sent("join")[0].layer == "A", "%s joined A" % at)
		var attempt := entry._attempt
		var runner := Runner.new()
		check(attempt.profile._predictor != null, "%s has a predictor" % at)
		attempt.profile._predictor = runner
		server.send({"type": "access", "allowed": true})
		await stream()
		var first := host.views[0]
		check(first.log == ["movement", "connect"] and not first.attached(),
			"%s: movement before the connect, no profile yet: %s" % [at, first.log])
		if outcome == "open":
			first.stub().answer("open")
			await frames()
		else:
			first.give_up(outcome)
			await until(func() -> bool: return host.views.size() == 2, at + " relay")
			await frames()
		var view: FakeView = host.views.back()
		check(view.attached() and attempt.profile._predictor == runner, "%s: the predictor is on the view" % at)
		if outcome == "open":
			check(view.attached_first == true, "%s: attached before the first picture" % at)
		else:
			over_relay(view, at)
			check(view.log.find("movement") >= 0 and view.log.find("movement") < view.log.find("connect"),
				"%s: the relay view is attached before it connects: %s" % [at, view.log])
		view.picture = {"frame": 7, "sequence": 1}
		view.movement_applied.emit(7, 1)
		server.send({"type": "objects", "frame": 7, "sequence": 1, "objects": [TARGET]})
		await until(func() -> bool: return not view.rows.is_empty(), at + " draws the target")
		# A finger on the target is what the predictor works on.
		attempt.event({"type": "submitted", "displayedRevision": 5})
		attempt.displayed = true
		var touch := InputEventScreenTouch.new()
		touch.position = Vector2(120, 110)
		touch.pressed = true
		check(attempt.profile.forward(touch, Rect2(20, 10, 200, 200), Rect2(0, 0, 100, 100), Vector2(100, 100), 2.0),
			"%s: the touch belongs to the profile" % at)
		await until(func() -> bool: return runner.snapshots > 0, at + " predicts")
		check(server.sent("join").size() == 1 and server.sent("fallback").is_empty(),
			"%s: one join and no downgrade: %s" % [at, server.messages])
		await leave()
	WebTransport._failed.clear()


func check_whole(label: Label, at: String) -> void:
	check(label.is_visible_in_tree() and label.get_visible_line_count() == label.get_line_count()
		and label.size.y >= label.get_combined_minimum_size().y - 1, "%s whole text: %s" % [at, label.text])


## The longest words, with every other line that can stand beside them.
func layouts() -> void:
	var original: Vector2i = root.size
	var longest := UNVERIFIED + " This game also uses UDP port 65535."
	await join(HTTP)
	await connecting_layouts(longest)
	await stream()
	await panel_layouts(longest)
	Layout.safe_override = Rect2()
	root.size = original
	await leave()


## Everything is on the screen and apart. The warnings are whole, except that with
## doubled text the longest of them can be scrolled to their end.
func connecting_layouts(longest: String) -> void:
	var screen := entry._connecting
	var theme: Theme = screen.theme
	var label := entry.get_node("%ConnectingWarning") as Label
	var notes := entry.get_node("%ConnectingNotes") as ScrollContainer
	for refused: bool in [false, true]:
		host.shaders_refused = refused
		entry._warn(longest)
		for variant: Array in [[false, false], [true, false], [false, true], [true, true]]:
			var large: bool = variant[0]
			var cutout: bool = variant[1]
			screen.theme = doubled(theme) if large else theme
			for window: Vector2i in SIZES:
				root.size = window
				Layout.safe_override = Rect2(Vector2(window) * 0.08, Vector2(window) * 0.86) if cutout else Rect2()
				screen._fit()
				await frames(5)
				var at := "connecting %dx%d%s%s%s" % [window.x, window.y, " large" if large else "",
					" cutout" if cutout else "", " without effects" if refused else ""]
				var area := (screen.get_node("SafeArea") as Control).get_global_rect().grow(1)
				var shown: Array[Control] = [screen.get_node("%Message"), screen.get_node("%Cancel"), notes]
				for index: int in shown.size():
					check(area.encloses(shown[index].get_global_rect()), "%s inside: %s %s in %s"
						% [at, shown[index].name, shown[index].get_global_rect(), area])
					for other: int in range(index + 1, shown.size()):
						check(not shown[index].get_global_rect().grow(-1).intersects(shown[other].get_global_rect()),
							"%s apart: %s %s" % [at, shown[index].name, shown[other].name])
				check_whole(label, at)
				if not (large and refused):
					check(notes.size.y >= label.size.y - 1, "%s nothing to scroll: %s of %s" % [at, notes.size, label.size])
				notes.scroll_vertical = int(label.size.y)
				await frames()
				check(absf(label.get_global_rect().end.y - notes.get_global_rect().end.y) < 3
					or notes.size.y >= label.size.y - 1, "%s the end can be reached" % at)
				notes.scroll_vertical = 0
	screen.theme = theme
	Layout.safe_override = Rect2()
	entry._warn("")
	host.shaders_refused = false
	entry._warn("")
	await frames()
	check(notes.visible and label.text == UNENCRYPTED, "the warning alone: %s" % label.text)


func panel_layouts(longest: String) -> void:
	var attempt := entry._attempt
	attempt.shared_screen = true
	attempt.transport.note = longest
	entry._connecting.hide()
	var panel := entry._panel
	var theme: Theme = panel.theme
	# The lines above the list have no width the first time the panel opens, so it is
	# opened once before it is measured.
	panel.open(attempt)
	await frames(5)
	panel.close()
	for large: bool in [false, true]:
		panel.theme = doubled(theme) if large else theme
		for window: Vector2i in SIZES:
			root.size = window
			await frames()
			panel.open(attempt)
			await frames(5)
			var at := "panel %dx%d%s" % [window.x, window.y, " large" if large else ""]
			var card := (panel.get_node("SafeArea/Card") as Control).get_global_rect().grow(1)
			var list := panel.get_node("%ProfileScroll") as ScrollContainer
			var line := panel.get_node("%Transport") as Label
			check_whole(line, at)
			for unique: String in ["%SharedScreen", "%Banner", "%ProfileScroll", "%Help"]:
				var part := panel.get_node(unique) as Control
				check(card.encloses(part.get_global_rect()), "%s %s inside the panel: %s in %s"
					% [at, unique, part.get_global_rect(), card])
			var slack: float = panel.get_node("SafeArea").scale.y + 1
			check(line.get_global_rect().position.x >= list.get_global_rect().position.x - slack
				and line.get_global_rect().end.x <= list.get_global_rect().end.x + slack, "%s within the list's width" % at)
			if not large:
				check(list.scroll_vertical == 0 and list.get_global_rect().grow(slack).encloses(line.get_global_rect()),
					"%s opens with the note in view: %s in %s" % [at, line.get_global_rect(), list.get_global_rect()])
			list.scroll_vertical = 0
			await frames()
			check(absf(line.get_global_rect().position.y - list.get_global_rect().position.y) < 60,
				"%s the note is at the list's top: %s" % [at, line.get_global_rect()])
			panel.close()
	panel.theme = theme


func doubled(theme: Theme) -> Theme:
	var large: Theme = theme.duplicate(true)
	large.default_font_size *= 2
	for type: String in large.get_font_size_type_list():
		for item: String in large.get_font_size_list(type):
			large.set_font_size(item, type, large.get_font_size(item, type) * 2)
	return large


func run() -> void:
	if server.listener.listen(0, "127.0.0.1") != OK:
		printerr("FAIL could not listen")
		quit(1)
		return
	process_frame.connect(server.poll)
	await first_join()
	await not_asking()
	await extension()
	await open_words()
	await missed_words()
	await remembered_while_connecting()
	await lost_after_open()
	await ended_while_connecting()
	await access_while_connecting()
	await name_lookup()
	await real_lookup()
	await time_limits()
	await prediction()
	await layouts()
	await real_receiver()
	print("Session transport: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
