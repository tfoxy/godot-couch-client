extends Node
## Hears the announcements that hosts send on UDP 13336, as `docs/discovery.md` defines
## them, and keeps those of the last 10 s. Its owner alone says when it listens; others
## read it.

## Each accepted announcement, as `HostMessages.decode_announcement` gives it.
signal announced(info: Dictionary)

const HostMessages = preload("host_messages.gd")
const MulticastLock = preload("multicast_lock.gd")
const PORT := 13336
## Announced hosts kept at once. Further ones are ignored until one of these expires.
const MAX_HOSTS := 32
const TIMEOUT_MS := 10000

## Not on Windows, where a listening socket could raise a firewall prompt.
var supported := OS.get_name() in ["Linux", "Android"]
var port := PORT
var lock := MulticastLock.new()
var now_ms: Callable = Time.get_ticks_msec

var _wanted := false
var _server: UDPServer
## By origin: `{"info": Dictionary, "heard_ms": int, "sender": String}`.
var _heard: Dictionary[String, Dictionary] = {}
## The senders of the kept announcements, by "address:port". Each shares the server's
## socket, so what is sent through it comes from the listening port.
var _senders: Dictionary[String, PacketPeerUDP] = {}
## The senders that `hold` gave out, once for each time.
var _held: Array[PacketPeerUDP] = []


## Starts or stops listening. A port that another program holds is left to it, and the
## next start tries again.
func set_listening(on: bool) -> void:
	if on == _wanted:
		return
	_wanted = on
	if on:
		_open()
	else:
		_close()


func is_listening() -> bool:
	return _server != null


## The port listened on, or 0.
func local_port() -> int:
	return 0 if _server == null else _server.get_local_port()


## `{"info": Dictionary, "age_ms": int}` for each host that is still announced.
func heard() -> Array[Dictionary]:
	_expire()
	var hosts: Array[Dictionary] = []
	for entry: Dictionary in _heard.values():
		hosts.append({"info": entry.info, "age_ms": int(now_ms.call()) - int(entry.heard_ms)})
	return hosts


## True while the host at `address` and `port` is announced.
func heard_at(address: String, port: int) -> bool:
	return not _last_of(address, port).is_empty()


## `{"sender": PacketPeerUDP, "id": String}` of the last announcement of the host at
## `address` and `port`, or `{}`. What is sent through the sender comes from the listening
## port. It is kept and read until `release`, also when its host is no longer announced.
func hold(address: String, port: int) -> Dictionary:
	var entry := _last_of(address, port)
	if entry.is_empty():
		return {}
	var sender := _senders[str(entry.sender)]
	_held.append(sender)
	return {"sender": sender, "id": entry.info.id}


func release(sender: PacketPeerUDP) -> void:
	_held.erase(sender)
	_release_senders()


func _last_of(address: String, port: int) -> Dictionary:
	_expire()
	for entry: Dictionary in _heard.values():
		if entry.info.host == address and entry.info.port == port:
			return entry
	return {}


## Reads the announcements that have arrived, without waiting for more.
func poll() -> void:
	if _server == null:
		return
	_expire()
	_server.poll()
	# The known senders first: a sender that is new here began to send after them, and the
	# last announcement of a host is the one that counts.
	for sender: PacketPeerUDP in _senders.values():
		_read(sender)
	while _server != null and _server.is_connection_available():
		_read(_server.take_connection())


func _ready() -> void:
	set_process(_server != null)


func _process(_delta: float) -> void:
	poll()


func _exit_tree() -> void:
	set_listening(false)


func _open() -> void:
	if not supported:
		return
	var server := UDPServer.new()
	# New senders that can wait to be read. More than are kept would only be dropped later.
	server.max_pending_connections = MAX_HOSTS
	if server.listen(port, "0.0.0.0") != OK:
		print("[announcements] UDP %d is not free" % port)
		return
	_server = server
	lock.acquire()
	set_process(true)


func _close() -> void:
	if _server == null:
		return
	set_process(false)
	_heard.clear()
	_senders.clear()
	_held.clear()
	_server.stop()
	_server = null
	lock.release()


## A sender that is not kept is released with its last reference, and the server forgets it.
func _read(sender: PacketPeerUDP) -> void:
	while sender.get_available_packet_count() > 0:
		var bytes := sender.get_packet()
		var address := sender.get_packet_ip()
		var info := HostMessages.decode_announcement(bytes, address)
		if info.is_empty():
			continue
		var origin: String = info.origin
		if not _heard.has(origin) and _heard.size() >= MAX_HOSTS:
			continue
		var key := "%s:%d" % [address, sender.get_packet_port()]
		var moved: bool = _heard.has(origin) and _heard[origin].sender != key
		_senders[key] = sender
		_heard[origin] = {"info": info, "heard_ms": int(now_ms.call()), "sender": key}
		if moved:
			_release_senders()
		announced.emit(info)


func _expire() -> void:
	var now := int(now_ms.call())
	var expired := false
	for origin: String in _heard.keys():
		if now - int(_heard[origin].heard_ms) >= TIMEOUT_MS:
			_heard.erase(origin)
			expired = true
	if expired:
		_release_senders()


func _release_senders() -> void:
	var kept := {}
	for entry: Dictionary in _heard.values():
		kept[entry.sender] = true
	for key: String in _senders.keys():
		if not kept.has(key) and not _held.has(_senders[key]):
			_senders.erase(key)
