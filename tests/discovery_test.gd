extends SceneTree

const Discovery = preload("res://net/discovery.gd")
const EXPECTED_PROBE: String = '{"t":"couchcoop-discover","v":1}'
const REPLY: String = '{"t":"couchcoop-host","v":1,"host":"lan-host","port":13338,"url":"http://lan-host:13338/","name":"Café"}'

var _failures: int = 0
var _passed: int = 0
var _found: Array[Dictionary] = []
var _lost: Array[String] = []
var _responder: PacketPeerUDP = PacketPeerUDP.new()
var _client: Discovery = Discovery.new()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if _responder.bind(0, "127.0.0.1") != OK:
		_check(false, "bind loopback responder")
		_finish()
		return
	var second_responder: PacketPeerUDP = PacketPeerUDP.new()
	if second_responder.bind(0, "127.0.0.1") != OK:
		_check(false, "bind second loopback responder")
		_finish()
		return

	root.add_child(_client)
	_client.targets = [
		["127.0.0.1", _responder.get_local_port()],
		["127.0.0.1", second_responder.get_local_port()],
	]
	_client.host_found.connect(func(info: Dictionary) -> void: _found.append(info))
	_client.host_lost.connect(func(origin: String) -> void: _lost.append(origin))
	_client.start()
	var first_probe: bool = await _receive_probe()
	var second_probe: bool = second_responder.get_available_packet_count() == 1
	second_probe = second_probe and second_responder.get_packet() == EXPECTED_PROBE.to_utf8_buffer()
	_check(first_probe and second_probe, "send exact probe to both targets")
	second_responder.close()

	_check(_reply(REPLY.to_utf8_buffer()) and await _wait_until(func() -> bool: return _found.size() == 1)
		and _found[0] == {
			"host": "lan-host", "port": 13338, "url": "http://lan-host:13338/",
			"name": "Café", "origin": "http://lan-host:13338",
		}, "emit complete host info from the advertised address and port")

	var next_probe: bool = await _receive_probe()
	var repeated: bool = _reply(REPLY.to_utf8_buffer())
	var sentinel: String = REPLY.replace("lan-host", "other-host")
	var sent_sentinel: bool = _reply(sentinel.to_utf8_buffer())
	var saw_sentinel: bool = await _wait_until(func() -> bool: return _found.size() >= 2)
	_check(next_probe and repeated and sent_sentinel and saw_sentinel
		and _found.size() == 2 and _found[1].host == "other-host",
		"probe again and suppress a repeated reply")
	# The first reply is older than this timeout. The repeated reply and the
	# sentinel arrived together, so both origins should still be live.
	_client.host_timeout_seconds = 0.8
	await process_frame
	_check(_lost.is_empty(), "refresh the timeout on a repeated reply")
	_client.host_timeout_seconds = 10.0

	var long_integer: String = "9".repeat(600)
	var nul_name: String = REPLY.replace("lan-host", "nul-name-host").replace("Café", r"a\u0000b")
	var extra_integer: String = REPLY.replace("lan-host", "extra-int-host").trim_suffix("}")
	extra_integer += ',"extra":%s}' % long_integer
	var malformed: Dictionary[String, PackedByteArray] = {
		"wrong message type": REPLY.replace("couchcoop-host", "different-host").to_utf8_buffer(),
		"NUL escape in message type": REPLY.replace("couchcoop-host", r"couchcoop\u0000-host").to_utf8_buffer(),
		"numeric message type": REPLY.replace('"t":"couchcoop-host"', '"t":1').to_utf8_buffer(),
		"wrong version": REPLY.replace('"v":1', '"v":2').to_utf8_buffer(),
		"missing version": REPLY.replace('"v":1,', "").to_utf8_buffer(),
		"string version": REPLY.replace('"v":1', '"v":"1"').to_utf8_buffer(),
		"decimal version": REPLY.replace('"v":1', '"v":1.0').to_utf8_buffer(),
		"exponent version": REPLY.replace('"v":1', '"v":1e0').to_utf8_buffer(),
		"missing port": REPLY.replace('"port":13338,', "").to_utf8_buffer(),
		"port zero": REPLY.replace('"port":13338', '"port":0').to_utf8_buffer(),
		"port above 65535": REPLY.replace('"port":13338', '"port":70000').to_utf8_buffer(),
		"decimal port": REPLY.replace('"port":13338', '"port":13338.0').to_utf8_buffer(),
		"600-digit port": REPLY.replace('"port":13338', '"port":' + long_integer).to_utf8_buffer(),
		"600-digit integer in an extra field": extra_integer.to_utf8_buffer(),
		"empty host": REPLY.replace('"host":"lan-host"', '"host":""').to_utf8_buffer(),
		"spaces-only host": _with_host("   "),
		"path in host": _with_host("lan-host/path"),
		"user info in host": _with_host("good@evil"),
		"query in host": _with_host("lan-host?key=value"),
		"space in host": _with_host("lan host"),
		"port in host": _with_host("lan-host:13338"),
		"long host": REPLY.replace("lan-host", "x".repeat(254)).to_utf8_buffer(),
		"object name": REPLY.replace('"name":"Café"', '"name":{}').to_utf8_buffer(),
		"NUL escape in name": nul_name.to_utf8_buffer(),
		"long url": REPLY.replace('"http://lan-host:13338/"', '"' + "x".repeat(513) + '"').to_utf8_buffer(),
		"missing name": REPLY.replace(',"name":"Café"', "").to_utf8_buffer(),
		"non-JSON bytes": "not JSON".to_utf8_buffer(),
		"empty datagram": PackedByteArray(),
		"trailing comma": (REPLY.trim_suffix("}") + ",}").to_utf8_buffer(),
		"invalid UTF-8": REPLY.replace("Café", "BAD").to_utf8_buffer(),
	}
	var bad_utf8: PackedByteArray = malformed["invalid UTF-8"]
	bad_utf8[REPLY.find("Café")] = 0xff
	malformed["invalid UTF-8"] = bad_utf8
	for label: String in malformed:
		var rejected_before: int = _client.invalid_replies
		var found_before: int = _found.size()
		var sent: bool = _reply(malformed[label])
		var counted: bool = await _wait_until(func() -> bool:
			return _client.invalid_replies > rejected_before or _found.size() > found_before)
		_check(sent and counted and _client.invalid_replies == rejected_before + 1
			and _found.size() == found_before, "ignore and count " + label)
	# Subsequent cases use independent signal counts so an earlier failure
	# reports the offending datagram without masking other checks.
	_found.clear()

	var ipv6: String = r'{"t":"couchcoop-host","\u0076":1,"host":"2001:db8::1","port":65535,'
	ipv6 += '"url":null,"name":null,"extra":[{"port":1.5}]}'
	_check(_reply(ipv6.to_utf8_buffer()) and await _wait_until(func() -> bool: return _found.size() == 1)
		and _found[0].origin == "http://[2001:db8::1]:65535"
		and _found[0].url == null and _found[0].name == null,
		"wrap IPv6 in origin and accept null advisory fields")

	_client.host_timeout_seconds = 0.1
	var expired: bool = await _wait_until(func() -> bool:
		return (_lost.has("http://[2001:db8::1]:65535") and _lost.has("http://lan-host:13338")
			and _lost.has("http://other-host:13338")))
	_check(expired, "emit host_lost for each expired origin")
	_client.host_timeout_seconds = 10.0
	_client.stop()
	_client.start()
	_check(await _receive_probe() and _reply(REPLY.to_utf8_buffer())
		and await _wait_until(func() -> bool: return _found.size() == 2),
		"restart discovery and rediscover the same host")
	_check(_reply(_with_host("192.0.2.10"))
		and await _wait_until(func() -> bool: return _found.size() == 3)
		and _found.back().origin == "http://192.0.2.10:13338", "accept an IPv4 host")

	var long_host: String = ("𐐀".repeat(63) + ".").repeat(3) + "𐐀".repeat(61)
	var escaped_host: String = long_host.replace("𐐀", r"\ud801\udc00")
	var long_url: String = r"\ud83d\ude00".repeat(512)
	var long_name: String = r"\ud83d\ude00".repeat(504) + "é" + r'\u005b\u005d\\\"' + "[[["
	var long_reply: String = '{"t":"couchcoop-host","v":1,"host":"%s","port":13338,' % escaped_host
	long_reply += '"url":"%s","name":"%s"}' % [long_url, long_name]
	_check(_reply(long_reply.to_utf8_buffer()) and await _wait_until(func() -> bool: return _found.size() == 4)
		and _found.back().origin == "http://%s:13338" % long_host
		and _found.back().url == "😀".repeat(512) and _found.back().name == "😀".repeat(504) + "é[]\\\"[[[",
		"accept a 253-character host and 512-character UTF-8 and escaped advisory fields")

	var literal_nul: String = REPLY.replace("lan-host", "literal-host").replace("Café", r"a\\u0000b")
	_check(_reply(literal_nul.to_utf8_buffer()) and await _wait_until(func() -> bool: return _found.size() == 5)
		and _found.back().name == r"a\u0000b", "preserve a literal backslash before u0000 in name")
	var digits: String = "9".repeat(512)
	var digit_name: String = REPLY.replace("lan-host", "digit-host").replace("Café", digits)
	_check(_reply(digit_name.to_utf8_buffer()) and await _wait_until(func() -> bool: return _found.size() == 6)
		and _found.back().name == digits, "accept 512 digits in a quoted name")

	for size: int in [8000, 65507]:
		await _check_nested("unclosed", "[".repeat(size))
		var pairs: int = size >> 1
		await _check_nested("closed", "[".repeat(pairs) + "0".repeat(size % 2) + "]".repeat(pairs))
	_finish()


func _with_host(host: String) -> PackedByteArray:
	return REPLY.replace('"host":"lan-host"', '"host":"%s"' % host).to_utf8_buffer()


func _check_nested(shape: String, payload: String) -> void:
	var rejected_before: int = _client.invalid_replies
	var bytes: PackedByteArray = payload.to_utf8_buffer()
	var started: int = Time.get_ticks_usec()
	var sent: bool = _reply(bytes)
	var counted: bool = await _wait_until(func() -> bool: return _client.invalid_replies > rejected_before)
	var elapsed_us: int = Time.get_ticks_usec() - started
	var label: String = "count %s nesting (%d bytes) within 100 ms" % [shape, bytes.size()]
	print("UDP timing: %s, %.3f ms" % [label, float(elapsed_us) / 1000.0])
	_check(sent and counted and _client.invalid_replies == rejected_before + 1 and elapsed_us < 100000, label)


func _receive_probe() -> bool:
	if not await _wait_until(func() -> bool: return _responder.get_available_packet_count() > 0):
		return false
	return _responder.get_packet() == EXPECTED_PROBE.to_utf8_buffer()


func _reply(bytes: PackedByteArray) -> bool:
	if bytes.is_empty():
		# PacketPeerUDP.put_packet sends nothing for an empty buffer.
		var send_empty: String = "import socket, sys\n"
		send_empty += "with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender:\n"
		send_empty += "    sender.sendto(b'', (sys.argv[1], int(sys.argv[2])))"
		return OS.execute("python3", ["-c", send_empty, _responder.get_packet_ip(),
			str(_responder.get_packet_port())]) == 0
	return _responder.set_dest_address(_responder.get_packet_ip(), _responder.get_packet_port()) == OK \
		and _responder.put_packet(bytes) == OK


func _wait_until(condition: Callable) -> bool:
	var deadline: int = Time.get_ticks_msec() + 2000
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await process_frame
	return condition.call()


func _check(ok: bool, label: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + label)
	if ok:
		_passed += 1
	else:
		_failures += 1


func _finish() -> void:
	_client.stop()
	_client.free()
	_responder.close()
	print("Discovery cases: %d passed, %d failed, 0 skipped" % [_passed, _failures])
	quit(0 if _failures == 0 else 1)
