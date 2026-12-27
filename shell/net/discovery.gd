extends Node
## Discovers protocol v1 hosts on the local network, by probing and, where a listener is
## set, by their announcements.

signal host_found(info: Dictionary)
signal host_lost(origin: String)

const HostMessages = preload("host_messages.gd")
const Announcements = preload("announcements.gd")
const PROBE: String = '{"t":"couchcoop-discover","v":1}'
const PROBE_INTERVAL_MSEC: int = 1000

var targets: Array = [
	["255.255.255.255", 13337],
	["255.255.255.255", 13338],
	["255.255.255.255", 13339],
	["255.255.255.255", 13340],
]
var host_timeout_seconds: float = 10.0
var invalid_replies: int = 0
var socket_errors: int = 0
## Read while discovery runs. Its owner starts and stops it, not this node.
var announcements: Announcements

var _socket: PacketPeerUDP = PacketPeerUDP.new()
var _next_probe_msec: int
var _last_seen_msec: Dictionary[String, int] = {}
## The identifiers of the hosts found, by origin.
var _ids: Dictionary[String, String] = {}
var _logged_socket_errors: Dictionary[String, bool] = {}


func start() -> void:
	if _socket.is_bound():
		return
	_follow_announcements()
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
	if _follows_announcements():
		announcements.announced.disconnect(_saw)
	_last_seen_msec.clear()
	_ids.clear()


## The identifier that the host found at `origin` last gave, or "".
func id_of(origin: String) -> String:
	return _ids.get(origin, "")


func _ready() -> void:
	set_process(_socket.is_bound() or _follows_announcements())


## On Android a socket that may broadcast holds a multicast lock of the engine's own, which
## is not to be held in the background.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		_socket.set_broadcast_enabled(false)
	elif what == NOTIFICATION_APPLICATION_RESUMED:
		_socket.set_broadcast_enabled(true)


func _exit_tree() -> void:
	stop()


## Reads the replies and announcements that have arrived, without waiting for more.
func read_replies() -> void:
	if _follows_announcements():
		announcements.poll()
	while _socket.is_bound() and _socket.get_available_packet_count() > 0:
		var info: Dictionary = _decode_reply(_socket.get_packet())
		if info.is_empty():
			invalid_replies += 1
			continue
		_saw(info)


func _process(_delta: float) -> void:
	read_replies()
	var now: int = Time.get_ticks_msec()
	for origin: String in _last_seen_msec.keys():
		if now - _last_seen_msec.get(origin, now) >= host_timeout_seconds * 1000.0 \
				and _last_seen_msec.erase(origin):
			_ids.erase(origin)
			host_lost.emit(origin)

	if _socket.is_bound() and now >= _next_probe_msec:
		_send_probes(now)


## Takes what the listener already holds, at its age, and each announcement from now on.
func _follow_announcements() -> void:
	if announcements == null or _follows_announcements():
		return
	announcements.announced.connect(_saw)
	set_process(true)
	for host: Dictionary in announcements.heard():
		_saw(host.info, host.age_ms)


func _follows_announcements() -> bool:
	return announcements != null and announcements.announced.is_connected(_saw)


## A reply and an announcement of one origin are one host.
func _saw(info: Dictionary, age_ms: int = 0) -> void:
	var at: int = Time.get_ticks_msec() - age_ms
	var origin: String = info.origin
	var known: bool = _last_seen_msec.has(origin)
	_last_seen_msec[origin] = maxi(_last_seen_msec.get(origin, at), at)
	if info.has("id"):
		_ids[origin] = info.id
	if not known:
		host_found.emit(info)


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
	return HostMessages.decode_reply(bytes)
