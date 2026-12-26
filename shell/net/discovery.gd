extends Node
## Discovers protocol v1 hosts on the local network.

signal host_found(info: Dictionary)
signal host_lost(origin: String)

const JsonDocument = preload("json_document.gd")
const HostOrigin = preload("host_origin.gd")
const PROBE: String = '{"t":"couchcoop-discover","v":1}'
const PROBE_INTERVAL_MSEC: int = 1000
# Each code point can use up to 12 bytes as an escaped surrogate pair.
const MAX_REPLY_BYTES: int = 16 * 1024

var targets: Array = [
	["255.255.255.255", 13337],
	["255.255.255.255", 13338],
	["255.255.255.255", 13339],
	["255.255.255.255", 13340],
]
var host_timeout_seconds: float = 10.0
var invalid_replies: int = 0
var socket_errors: int = 0

var _socket: PacketPeerUDP = PacketPeerUDP.new()
var _next_probe_msec: int
var _last_seen_msec: Dictionary[String, int] = {}
var _logged_socket_errors: Dictionary[String, bool] = {}


func start() -> void:
	if _socket.is_bound():
		return
	_socket.set_broadcast_enabled(true)
	var error: Error = _socket.bind(0)
	if error != OK:
		_record_socket_error("bind", error)
		return
	set_process(true)
	_send_probes(Time.get_ticks_msec())


func stop() -> void:
	set_process(false)
	_socket.close()
	_last_seen_msec.clear()


func _ready() -> void:
	set_process(_socket.is_bound())


func _exit_tree() -> void:
	stop()


## Reads the replies that have arrived, without waiting for more.
func read_replies() -> void:
	var now: int = Time.get_ticks_msec()
	while _socket.is_bound() and _socket.get_available_packet_count() > 0:
		var info: Dictionary = _decode_reply(_socket.get_packet())
		if info.is_empty():
			invalid_replies += 1
			continue
		var origin: String = info.origin
		var known: bool = _last_seen_msec.has(origin)
		_last_seen_msec[origin] = now
		if not known:
			host_found.emit(info)


func _process(_delta: float) -> void:
	read_replies()
	var now: int = Time.get_ticks_msec()
	for origin: String in _last_seen_msec.keys():
		if now - _last_seen_msec.get(origin, now) >= host_timeout_seconds * 1000.0 \
				and _last_seen_msec.erase(origin):
			host_lost.emit(origin)

	if _socket.is_bound() and now >= _next_probe_msec:
		_send_probes(now)


func _send_probes(now: int) -> void:
	_next_probe_msec = now + PROBE_INTERVAL_MSEC
	var probe: PackedByteArray = PROBE.to_utf8_buffer()
	for target: Array in targets:
		var error: Error = _socket.set_dest_address(target[0], target[1])
		if error == OK:
			error = _socket.put_packet(probe)
		if error != OK:
			_record_socket_error("send", error)


func _record_socket_error(operation: String, error: Error) -> void:
	socket_errors += 1
	if not _logged_socket_errors.has(operation):
		_logged_socket_errors[operation] = true
		print("[discovery] UDP %s failed (%d)" % [operation, error])


func _decode_reply(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() > MAX_REPLY_BYTES:
		return {}
	var data: Variant = JsonDocument.parse(bytes, true)
	if not data is Dictionary:
		return {}
	var reply: Dictionary = data
	var reply_type: Variant = reply.get("t")
	var version: Variant = reply.get("v")
	var port: Variant = reply.get("port")
	var host: Variant = reply.get("host")
	if not reply_type is String or reply_type != "couchcoop-host" or not version is float or version != 1.0:
		return {}
	if not port is float or port < 1 or port > 65535:
		return {}
	if not host is String or host.is_empty() or host.length() > 253:
		return {}
	if not reply.has("url") or not reply.has("name"):
		return {}
	var url: Variant = reply["url"]
	var advisory_name: Variant = reply["name"]
	if not _valid_advisory(url) or not _valid_advisory(advisory_name):
		return {}
	var authority: String = host
	if authority.contains(":") and not (authority.begins_with("[") and authority.ends_with("]")):
		authority = "[%s]" % authority
	var origin: String = HostOrigin.normalize("http://%s:%d" % [authority, int(port)])
	if origin.is_empty():
		return {}
	return {
		"host": host, "port": int(port), "url": url, "name": advisory_name,
		"origin": origin,
	}


func _valid_advisory(value: Variant) -> bool:
	return value == null or (value is String and value.length() <= 512)
