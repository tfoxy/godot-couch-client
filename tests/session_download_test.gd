extends SceneTree
## The polled downloads of the way back against an HTTPRequest's, and that nothing waits for
## a host that has gone silent.

const Host = preload("res://shell/session/host.gd")
const Scene = preload("res://shell/session/entry.tscn")
const Entry = preload("res://shell/session/entry.gd")
const LIMIT := 100
## A step that takes longer than this has not returned at once, and a frame this much longer
## than one without requests has been held up.
const AT_ONCE_USEC := 20000


## One download in flight.
class Pending extends RefCounted:
	var reply: Dictionary
	var done := false
	var msec := 0

	func start(host: Host, path: String, limit: int, offer: bool) -> void:
		var since := Time.get_ticks_msec()
		reply = await host._download(path, limit, offer)
		msec = Time.get_ticks_msec() - since
		done = true


var passed := 0
var failed := 0
var origins: Dictionary
var stalls: Dictionary


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var config: Dictionary = JSON.parse_string(OS.get_cmdline_user_args()[0])
	origins = config.origins
	stalls = config.stalls
	# First, while no earlier request holds a resolver slot.
	await lookups()
	await replies()
	await certificates()
	await unreachable()
	await letting_go()
	await hurrying()
	await silence()
	print("Session download: %d passed, %d failed" % [passed, failed])
	quit(1 if failed > 0 else 0)


func open(origin: String, eager: bool) -> Host:
	var host := Host.new(origin)
	root.add_child(host)
	host.polled.eager = eager
	return host


## Starts a download and checks that it went the way asked for.
func start(host: Host, path: String, limit := LIMIT, offer := false) -> Pending:
	var pending := Pending.new()
	var since := Time.get_ticks_usec()
	pending.start(host, path, limit, offer)
	var spent := Time.get_ticks_usec() - since
	check(spent < AT_ONCE_USEC, "%s%s started in %d us" % [host.origin, path, spent])
	if not pending.done:
		var requests := host.find_children("*", "HTTPRequest", false, false).size()
		check(host.polled.get_child_count() > 0 if host.polled.eager else requests > 0,
				"%s%s took the other path" % [host.origin, path])
	return pending


func download(origin: String, path: String, eager: bool, limit := LIMIT, offer := false) -> Dictionary:
	var host := open(origin, eager)
	var pending := start(host, path, limit, offer)
	while not pending.done:
		await process_frame
	host.free()
	return pending.reply


## Both ways give the same reply, and it is the expected one.
func same(origin: String, path: String, expected: Dictionary, limit := LIMIT, offer := false) -> void:
	var plain := await download(origin, path, false, limit, offer)
	var polled := await download(origin, path, true, limit, offer)
	var label := "%s%s" % [origin, path]
	check(plain == polled, "%s: HTTPRequest %s, polled %s" % [label, plain, polled])
	for key: String in expected:
		check(polled.get(key) == expected[key], "%s %s: %s" % [label, key, polled])


## The id a lookup of a cached name gets now, which is the first free slot.
func free_slot() -> int:
	var id := IP.resolve_hostname_queue_item("localhost")
	IP.erase_resolve_item(id)
	return id


## A request dropped while its name is looked up keeps the lookup's slot until the lookup has
## ended, or the next name to take the slot could get this one's address. The next request
## then gives the slot back, or the engine would run out of them.
func lookups() -> void:
	IP.resolve_hostname("localhost")
	var first := free_slot()
	var host := open("https://dropped-%d.invalid:13337" % Time.get_ticks_usec(), true)
	start(host, "/ok")
	var since := Time.get_ticks_usec()
	host.free()
	var spent := Time.get_ticks_usec() - since
	check(spent < AT_ONCE_USEC, "freeing during a lookup took %d us" % spent)
	var held := free_slot()
	check(held != first, "the dropped lookup's slot %d was given back at once" % first)
	if held != first:
		var deadline := Time.get_ticks_msec() + 10000
		while IP.get_resolve_item_status(first) == IP.RESOLVER_STATUS_WAITING and Time.get_ticks_msec() < deadline:
			await process_frame
		await download(origins.https, "/ok", true)
		var after := free_slot()
		check(after == first, "the ended lookup's slot %d is still taken: %d is next" % [first, after])


func replies() -> void:
	var body := '{"word": "picture"}'.to_utf8_buffer()
	var refused := func(result: int, status: int) -> Dictionary:
		return {"error": "unavailable", "result": result, "status": status}
	for where: String in ["https", "http", "name", "ipv6"]:
		await same(origins[where], "/ok", {"bytes": body, "type": "application/json"})
	# The name goes out in lowercase, however the address is written.
	await same(origins.name.replace("localhost", "LocalHost"), "/request", {}, 4096)
	for where: String in ["https", "http"]:
		var origin: String = origins[where]
		await same(origin, "/ok", {"bytes": body}, body.size())
		await same(origin, "/ok", refused.call(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, 200), body.size() - 1)
		await same(origin, "/chunked", {"bytes": body})
		await same(origin, "/eof", {"bytes": body})
		await same(origin, "/empty", {"bytes": PackedByteArray()})
		await same(origin, "/no-content", {"error": "refused", "status": 204})
		await same(origin, "/moved", refused.call(HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED, 301))
		await same(origin, "/found", refused.call(HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED, 302))
		await same(origin, "/kept", refused.call(HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED, 308))
		await same(origin, "/missing", {"error": "refused", "status": 404})
		await same(origin, "/missing", {"error": "legacy"}, LIMIT, true)
		await same(origin, "/gone", {"error": "legacy"}, LIMIT, true)
		await same(origin, "/broken", {"error": "refused", "status": 500}, LIMIT, true)
		await same(origin, "/big", refused.call(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, 200))
		await same(origin, "/big-error", refused.call(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, 503))
		await same(origin, "/big-chunked", refused.call(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, 200))
		await same(origin, "/big-eof", refused.call(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, 200))
		# Nothing is unpacked, since nothing asks for compression.
		await same(origin, "/gzip", {})
		var packed := await download(origin, "/gzip", true)
		check(packed.get("bytes", PackedByteArray()) != body, "a compressed body is left alone: %s" % packed)
		# The request's own lines, header by header.
		await same(origin, "/request", {}, 4096)
		var sent := await download(origin, "/request", true, 4096)
		var text: String = sent.get("bytes", PackedByteArray()).get_string_from_utf8()
		check(text.begins_with("GET /request HTTP/1.1\r\n") and "\r\nCache-Control: no-store\r\n" in text
				and not "accept-encoding" in text.to_lower(), "the request: " + text)
		for path: String in ["/close-before", "/close-headers", "/close-body", "/close-chunked"]:
			await same(origin, path, {"error": "unavailable"})


func certificates() -> void:
	for where: String in ["untrusted", "other_name"]:
		await same(origins[where], "/ok", {"error": "unavailable", "result": HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR})


func unreachable() -> void:
	await same(origins.refused, "/ok", {"error": "unavailable", "result": HTTPRequest.RESULT_CANT_CONNECT})
	await same(origins.unresolved, "/ok", {"error": "unavailable", "result": HTTPRequest.RESULT_CANT_RESOLVE})


## The longest of `count` frames, in microseconds.
func worst_frame(count: int) -> int:
	var worst := 0
	var last := Time.get_ticks_usec()
	for i: int in count:
		await process_frame
		var now := Time.get_ticks_usec()
		worst = maxi(worst, now - last)
		last = now
	return worst


## Cancel, a new epoch, leaving and freeing do not wait for a host that has gone silent.
func letting_go() -> void:
	var places := stalls.duplicate()
	places.unresolved = origins.unresolved
	for stage: String in places:
		for action: String in ["cancel", "epoch", "leave", "free", "free host"]:
			var entry: Entry = Scene.instantiate()
			entry.announcements.port = 0
			entry.get_node("HostsScreen")._discovery.targets = []
			root.add_child(entry)
			var host := Host.new(places[stage])
			entry.add_child(host)
			entry._host = host
			entry._host_name = "Fixture"
			entry._hosts.dismiss()
			host.polled.eager = true
			entry._connecting.present("Fixture")
			entry._fetch(host)
			# Long enough to reach the stall. A name may be given up on sooner.
			await worst_frame(1 if stage == "unresolved" else 6)
			check(stage == "unresolved" or host.polled.get_child_count() == 1, "%s is pending" % stage)
			var since := Time.get_ticks_usec()
			match action:
				"cancel":
					entry._abandon_offer()
				"epoch":
					entry.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
					entry.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
				"leave":
					entry._leave()
				"free":
					entry.free()
				"free host":
					entry.return_to_hosts("")
					host.free()
			var spent := Time.get_ticks_usec() - since
			check(spent < AT_ONCE_USEC, "%s during a %s stall took %d us" % [action, stage, spent])
			await worst_frame(2)
			if is_instance_valid(entry):
				since = Time.get_ticks_usec()
				entry.free()
				spent = Time.get_ticks_usec() - since
				check(spent < AT_ONCE_USEC, "closing after %s during a %s stall took %d us" % [action, stage, spent])
			check(not is_instance_valid(host), "%s during a %s stall keeps no host" % [action, stage])


## What `hurry` is given is polled several times in a frame on the way back and once a frame
## otherwise, and dropped when it is done or its owner is gone.
func hurrying() -> void:
	for eager: bool in [true, false]:
		var host := open(origins.https, eager)
		var frames: Array[int] = []
		host.polled.hurry(func() -> bool:
			frames.append(Engine.get_process_frames())
			return frames.size() == 6)
		await worst_frame(8)
		var used := {}
		for frame: int in frames:
			used[frame] = true
		check(frames.size() == 6 and (used.size() < 6 if eager else used.size() == 6),
				"eager %s: %d polls in %d frames" % [eager, frames.size(), used.size()])
		var owner := Node.new()
		host.polled.hurry(owner.is_inside_tree)
		owner.free()
		await worst_frame(2)
		check(host.polled._others.is_empty(), "eager %s: polls kept: %s" % [eager, host.polled._others])
		host.free()


## The longest frame while one host has `paths` in flight.
func worst_frame_with(origin: String, paths: Array) -> int:
	var host := open(origin, true)
	for path: String in paths:
		start(host, path)
	# A control socket that never opens shares the requests' time.
	host.polled.hurry(func() -> bool: return false)
	var worst := await worst_frame(60)
	check(host.polled.get_child_count() == paths.size(), "%s%s ended early" % [origin, paths])
	host.free()
	return worst


## Silence does not make the frames longer, and every kind of it ends at the time limit, as
## an HTTPRequest's does.
func silence() -> void:
	var quiet := await worst_frame(60)
	# The host has one budget for all its requests together.
	var cases: Array = [[origins.https, ["/stall-before", "/stall-headers", "/stall-body"]]]
	for stage: String in stalls:
		cases.append([stalls[stage], ["/ok"]])
	for case: Array in cases:
		var busy := await worst_frame_with(case[0], case[1])
		check(busy - quiet <= AT_ONCE_USEC, "%s%s: a frame took %d us, %d us without a request"
				% [case[0], case[1], busy, quiet])
		print("Longest frame: %d us with %s stalled, %d us without a request" % [busy, case[1], quiet])
	var hosts: Array[Host] = []
	var pending: Array[Pending] = []
	for stage: String in stalls:
		for eager: bool in [true, false]:
			hosts.append(open(stalls[stage], eager))
			pending.append(start(hosts[-1], "/ok"))
	while not pending.all(func(one: Pending) -> bool: return one.done):
		await process_frame
	for i: int in stalls.size():
		var stage: String = stalls.keys()[i]
		var polled := pending[2 * i]
		var plain := pending[2 * i + 1]
		check(polled.reply == plain.reply
				and polled.reply == {"error": "unavailable", "result": HTTPRequest.RESULT_TIMEOUT},
				"%s: HTTPRequest %s, polled %s" % [stage, plain.reply, polled.reply])
		check(polled.msec >= 14900 and polled.msec < 17000, "%s timed out after %d ms" % [stage, polled.msec])
	for host: Host in hosts:
		host.free()
