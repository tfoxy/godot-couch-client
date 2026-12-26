extends Node
## Turns the local name of a scanned or pasted join link into an origin, with the engine's
## resolver queue. One name at a time.

## "" when the name has no address on the local network, or none in time.
signal finished(origin: String)

const HostOrigin = preload("res://shell/net/host_origin.gd")

const SECONDS := 3.0

## Lookups given up while the engine still ran them, the name of each by its item. Their slots
## stay taken until it is done: a freed one could be reused and then get this lookup's answer.
static var _abandoned := {}

var _item := IP.RESOLVER_INVALID_ID
var _host := ""
var _port := 0
var _waited := 0.0
var running: bool:
	get:
		return _item != IP.RESOLVER_INVALID_ID


func start(host: String, port: int) -> void:
	cancel()
	_release_abandoned()
	_host = host
	_port = port
	_waited = 0.0
	# The engine works through its names one at a time, so one it still has is not queued twice.
	var taken: Variant = _abandoned.find_key(host)
	if taken == null:
		_item = _queue(host)
	else:
		_item = taken
		_abandoned.erase(taken)
	if _item == IP.RESOLVER_INVALID_ID:
		finished.emit("")


## Nothing is emitted for a cancelled name.
func cancel() -> void:
	if running:
		if _status(_item) == IP.RESOLVER_STATUS_WAITING:
			_abandoned[_item] = _host
		else:
			_erase(_item)
		_item = IP.RESOLVER_INVALID_ID


## One step of the waiting, called every frame.
func advance(delta: float) -> void:
	if not running:
		return
	_waited += delta
	var status := _status(_item)
	if status == IP.RESOLVER_STATUS_WAITING and _waited < SECONDS:
		return
	var address := _address(_item) if status == IP.RESOLVER_STATUS_DONE else ""
	cancel()
	# Refuses a public address.
	finished.emit("" if address.is_empty() else HostOrigin.session_origin("%s:%d" % [address, _port]))


func _process(delta: float) -> void:
	advance(delta)


func _notification(what: int) -> void:
	if what == NOTIFICATION_EXIT_TREE:
		cancel()


## Frees the slots of given-up lookups that the engine is done with; their replies are dropped.
func _release_abandoned() -> void:
	for item: int in _abandoned.keys():
		if _status(item) != IP.RESOLVER_STATUS_WAITING:
			_erase(item)
			_abandoned.erase(item)


# The engine calls, apart so that a test can stand in for them.
func _queue(host: String) -> int:
	# An address kept from another network would be stale.
	IP.clear_cache(host)
	return IP.resolve_hostname_queue_item(host, IP.TYPE_IPV4)


func _status(item: int) -> IP.ResolverStatus:
	return IP.get_resolve_item_status(item)


func _address(item: int) -> String:
	return IP.get_resolve_item_address(item)


func _erase(item: int) -> void:
	IP.erase_resolve_item(item)
