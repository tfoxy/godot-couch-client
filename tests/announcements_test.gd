extends SceneTree
## The announcement listener on loopback, and discovery's merge of announcements and replies.

const Announcements = preload("res://net/announcements.gd")
const Discovery = preload("res://net/discovery.gd")
const TroubleReport = preload("res://net/trouble_report.gd")
const ID := "0123456789abcdef0123456789abcdef"


## Stands in for Android's multicast lock.
class FakeLock extends "res://net/multicast_lock.gd":
	var acquired := 0
	var released := 0

	func acquire() -> void:
		acquired += 1

	func release() -> void:
		released += 1


var _passed := 0
var _failures := 0
var _clock := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_check_preset()
	await _check_hearing()
	await _check_flood()
	await _check_busy_port()
	await _check_lock()
	await _check_merge()
	await _check_report()
	print("Announcement cases: %d passed, %d failed, 0 skipped" % [_passed, _failures])
	quit(0 if _failures == 0 else 1)


## Android drops broadcasts without the lock, which needs the permission.
func _check_preset() -> void:
	var presets := ConfigFile.new()
	_check(presets.load("res://export_presets.cfg") == OK
		and presets.get_value("preset.0", "platform", "") == "Android"
		and presets.get_value("preset.0.options", "permissions/change_wifi_multicast_state", false) == true,
		"the Android preset asks for CHANGE_WIFI_MULTICAST_STATE")


func _check_hearing() -> void:
	var listener := _listener()
	_clock = 0
	listener.now_ms = func() -> int: return _clock
	var seen: Array[Dictionary] = []
	listener.announced.connect(func(info: Dictionary) -> void: seen.append(info))
	listener.set_listening(true)
	_check(listener.supported and listener.is_listening() and listener.local_port() > 0, "listens on Linux")
	var sender := _sender(listener)

	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return seen.size() == 1) and seen[0] == {
		"host": "127.0.0.1", "port": 13338, "name": "Den", "origin": "http://127.0.0.1:13338", "id": ID,
	}, "hears an announcement: %s" % [seen])

	# Each is followed by a sound one, which shows that the refused one was read.
	var spoofed := _announcement(13339, "192.168.1.5")
	var refused: Array[PackedByteArray] = [spoofed, "not JSON".to_utf8_buffer(),
		_announcement(13339, "127.0.0.1", "x".repeat(512))]
	for index: int in refused.size():
		sender.put_packet(refused[index])
		sender.put_packet(_announcement(14000 + index))
		_check(await _until(func() -> bool: return seen.size() == 2 + index)
			and seen.back().port == 14000 + index, "refuses datagram %d" % index)
	var stranger := _sender(listener)
	stranger.put_packet(spoofed)
	sender.put_packet(_announcement(14003))
	_check(await _until(func() -> bool: return seen.size() == 5) and listener.heard().size() == 5
		and _ports(listener) == [13338, 14000, 14001, 14002, 14003], "keeps no spoofed host: %s" % [_ports(listener)])

	_clock = 5000
	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return seen.size() == 6), "hears a repeat")
	_clock = 9999
	_check(listener.heard().size() == 5 and listener.heard()[0].age_ms == 4999, "keeps a host for 10 s")
	_clock = 10000
	_check(_ports(listener) == [13338], "drops the hosts not heard for 10 s: %s" % [_ports(listener)])
	_clock = 15000
	_check(listener.heard().is_empty(), "a repeat refreshes for 10 s and no longer")
	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return listener.heard().size() == 1), "hears the same sender again")

	listener.set_listening(false)
	_check(not listener.is_listening() and listener.heard().is_empty() and listener.local_port() == 0,
		"stops and forgets")
	sender.close()
	stranger.close()
	listener.free()


func _check_flood() -> void:
	var listener := _listener()
	_clock = 0
	listener.now_ms = func() -> int: return _clock
	listener.set_listening(true)
	var early := _sender(listener)
	early.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return listener.heard().size() == 1), "a host before the flood")

	# One socket that names many ports, and many sockets.
	var one := _sender(listener)
	for index: int in 100:
		one.put_packet(_announcement(20000 + index))
	await _settle()
	var senders: Array[PacketPeerUDP] = []
	for index: int in 100:
		senders.append(_sender(listener))
		senders.back().put_packet(_announcement(21000 + index))
		if index % 16 == 15:
			await process_frame
	await _settle()
	_check(listener.heard().size() == Announcements.MAX_HOSTS, "keeps 32 hosts: %d" % listener.heard().size())

	_clock = 8000
	early.put_packet(_announcement(13338))
	await _settle()
	_clock = 10000
	_check(_ports(listener) == [13338], "the host from before the flood stays: %s" % [_ports(listener)])
	var late := _sender(listener)
	late.put_packet(_announcement(13339))
	_check(await _until(func() -> bool: return listener.heard().size() == 2), "room again once the flood expires")

	for sender: PacketPeerUDP in senders:
		sender.close()
	early.close()
	one.close()
	late.close()
	listener.free()


func _check_busy_port() -> void:
	var holder := PacketPeerUDP.new()
	_check(holder.bind(0, "0.0.0.0") == OK, "another program's socket")
	var listener := _listener()
	listener.port = holder.get_local_port()
	listener.set_listening(true)
	_check(not listener.is_listening() and (listener.lock as FakeLock).acquired == 0,
		"a taken port is left alone, with no lock")
	holder.close()
	listener.set_listening(true)
	_check(not listener.is_listening(), "asking again while it is on tries nothing")
	listener.set_listening(false)
	listener.set_listening(true)
	_check(listener.is_listening(), "the next start takes the freed port")

	var second := _listener()
	second.port = listener.local_port()
	second.set_listening(true)
	_check(second.is_listening(), "a second listener on the port is no error")
	second.set_listening(false)
	var sender := _sender(listener)
	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return listener.heard().size() == 1), "the first still hears after it")
	sender.close()
	listener.free()
	second.free()


func _check_lock() -> void:
	var listener := _listener()
	var lock := listener.lock as FakeLock
	listener.set_listening(false)
	_check(lock.acquired == 0 and lock.released == 0, "no lock before listening")
	for round_number: int in 3:
		listener.set_listening(true)
		listener.set_listening(true)
		await process_frame
		_check(lock.acquired == round_number + 1 and lock.released == round_number, "one lock while listening")
		listener.set_listening(false)
		listener.set_listening(false)
		_check(lock.released == round_number + 1, "released with the socket")
	listener.set_listening(true)
	root.remove_child(listener)
	_check(lock.acquired == 4 and lock.released == 4 and not listener.is_listening(), "released on leaving the tree")
	listener.free()
	_check(lock.released == 4, "and only once")

	var unsupported := _listener()
	unsupported.supported = false
	unsupported.set_listening(true)
	_check(not unsupported.is_listening() and (unsupported.lock as FakeLock).acquired == 0,
		"no socket and no lock where it does not listen")
	unsupported.free()


func _check_merge() -> void:
	var responder := PacketPeerUDP.new()
	_check(responder.bind(0, "127.0.0.1") == OK, "bind loopback responder")
	var listener := _listener()
	var discovery := Discovery.new()
	discovery.targets = [["127.0.0.1", responder.get_local_port()]]
	discovery.announcements = listener
	root.add_child(discovery)
	var found: Array[Dictionary] = []
	var lost: Array[String] = []
	discovery.host_found.connect(func(info: Dictionary) -> void: found.append(info))
	discovery.host_lost.connect(func(origin: String) -> void: lost.append(origin))

	discovery.start()
	_check(not listener.is_listening(), "discovery does not start the listener")
	discovery.stop()
	# The answer below goes to the socket of the next start, not to this one's.
	OS.delay_msec(20)
	while responder.get_available_packet_count() > 0:
		responder.get_packet()
	listener.set_listening(true)
	discovery.start()
	var sender := _sender(listener)
	_check(await _until(func() -> bool: return responder.get_available_packet_count() > 0), "a probe")
	responder.get_packet()
	responder.set_dest_address(responder.get_packet_ip(), responder.get_packet_port())

	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return found.size() == 1) and found[0].origin == "http://127.0.0.1:13338",
		"an announced host is found: %s" % [found])
	# The second reply's origin shows that the first one was read.
	responder.put_packet(_reply(13338))
	responder.put_packet(_reply(13339))
	_check(await _until(func() -> bool: return found.size() >= 2) and found.size() == 2
		and found[1].origin == "http://127.0.0.1:13339", "a reply of the same origin is the same host: %s" % [found])
	sender.put_packet(_announcement(13339))
	sender.put_packet(_announcement(13340))
	_check(await _until(func() -> bool: return found.size() >= 3) and found.size() == 3
		and found[2].origin == "http://127.0.0.1:13340", "an announcement of a replied origin too")

	# Announcements alone keep a host, past the time that a reply gave it.
	discovery.host_timeout_seconds = 0.4
	var until_ms := Time.get_ticks_msec() + 900
	while Time.get_ticks_msec() < until_ms:
		sender.put_packet(_announcement(13340))
		await create_timer(0.05).timeout
	_check(lost.size() == 2 and not lost.has("http://127.0.0.1:13340"),
		"repeated announcements keep a host: %s" % [lost])
	_check(await _until(func() -> bool: return lost.has("http://127.0.0.1:13340")), "and it expires without them")

	discovery.host_timeout_seconds = 10.0
	found.clear()
	discovery.stop()
	_check(listener.is_listening(), "discovery does not stop the listener")
	sender.put_packet(_announcement(13341))
	_check(await _until(func() -> bool: return listener.heard().size() == 4) and found.is_empty(),
		"a stopped discovery hears nothing: %s" % [found])
	discovery.start()
	_check(found.size() == 4, "starting takes what the listener holds: %d" % found.size())
	discovery.stop()

	# What the listener holds keeps its age.
	found.clear()
	lost.clear()
	await create_timer(0.3).timeout
	discovery.host_timeout_seconds = 0.2
	discovery.start()
	_check(await _until(func() -> bool: return lost.size() == 4) and found.size() == 4,
		"an old announcement expires at its age: %d" % lost.size())
	discovery.stop()

	# An announcement that has arrived and no frame has read.
	discovery.host_timeout_seconds = 10.0
	found.clear()
	discovery.start()
	found.clear()
	sender.put_packet(_announcement(13342))
	OS.delay_msec(20)
	discovery.read_replies()
	_check(found.size() == 1 and found[0].port == 13342, "read_replies reads announcements: %s" % [found])

	sender.close()
	responder.close()
	discovery.free()
	listener.free()


## Three messages through the socket that heard the host, kept past the host's expiry.
func _check_report() -> void:
	var listener := _listener()
	_clock = 0
	listener.now_ms = func() -> int: return _clock
	listener.set_listening(true)
	var nobody := TroubleReport.new(listener, "127.0.0.1", 13338, "timeout", "http://127.0.0.1:13338")
	_check(not nobody.tick(0), "nothing to tell a host that is not announced")
	var sender := _sender(listener)
	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return listener.heard_at("127.0.0.1", 13338))
		and not listener.heard_at("127.0.0.1", 13339) and not listener.heard_at("192.168.1.5", 13338),
		"knows the announced address and port")
	var report := TroubleReport.new(listener, "127.0.0.1", 13338, "refused", "http://127.0.0.1:13338")
	_check(report.tick(0) and report.tick(999), "three to send")
	_clock = 10000
	_check(listener.heard().is_empty() and listener._senders.size() == 1, "a held sender stays")
	sender.put_packet(_announcement(13338))
	_check(await _until(func() -> bool: return listener.heard_at("127.0.0.1", 13338)),
		"and is still read, so its host is heard again")
	_clock = 20000
	_check(listener.heard().is_empty(), "until it expires once more")
	_check(report.tick(1000) and not report.tick(2000) and listener._senders.is_empty(),
		"and is let go after the third")
	var texts: Array[String] = []
	var from := listener.local_port()
	_check(await _until(func() -> bool: return sender.get_available_packet_count() == 3), "three messages")
	while sender.get_available_packet_count() > 0:
		texts.append(sender.get_packet().get_string_from_utf8())
		_check(sender.get_packet_port() == from, "from the listening port: %d" % sender.get_packet_port())
	var expected := '{"t":"couchcoop-trouble","v":1,"id":"%s","port":13338,"code":"refused"}' % ID
	_check(texts == [expected, expected, expected] and not report.tick(3000), "as the contract has it: %s" % [texts])
	sender.close()
	listener.free()


func _listener() -> Announcements:
	var listener := Announcements.new()
	listener.port = 0
	listener.lock = FakeLock.new()
	root.add_child(listener)
	return listener


func _sender(listener: Announcements) -> PacketPeerUDP:
	var sender := PacketPeerUDP.new()
	_check_quietly(sender.bind(0, "127.0.0.1") == OK
		and sender.set_dest_address("127.0.0.1", listener.local_port()) == OK, "bind a loopback sender")
	return sender


func _announcement(port: int, host := "127.0.0.1", host_name := "Den") -> PackedByteArray:
	return JSON.stringify({"t": "couchcoop-announce", "v": 1, "id": ID, "host": host, "port": port,
		"name": host_name}).to_utf8_buffer()


func _reply(port: int) -> PackedByteArray:
	return JSON.stringify({"t": "couchcoop-host", "v": 1, "host": "127.0.0.1", "port": port,
		"url": null, "name": "Den"}).to_utf8_buffer()


func _ports(listener: Announcements) -> Array:
	var ports: Array = listener.heard().map(func(host: Dictionary) -> int: return host.info.port)
	ports.sort()
	return ports


## Frames enough to read all that loopback has delivered.
func _settle() -> void:
	for frame: int in 5:
		await process_frame


func _until(condition: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + 2000
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await process_frame
	return condition.call()


func _check_quietly(ok: bool, label: String) -> void:
	if not ok:
		_check(false, label)


func _check(ok: bool, label: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + label)
	if ok:
		_passed += 1
	else:
		_failures += 1
