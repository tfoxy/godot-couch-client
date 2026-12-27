extends Node
## Finds out why a host does not answer, beside the connection attempt. It only looks:
## the attempt and its requests are as they would be without it. See docs/discovery.md.

## The cause while the attempt is still running: at the deadline, or sooner for a
## host that is elsewhere. The report's `elsewhere` says which host is.
signal interim(report: Dictionary)
## The cause of a failed attempt, once.
signal finished(report: Dictionary)

const Discovery = preload("discovery.gd")
const HostOrigin = preload("host_origin.gd")

## In milliseconds from the player's selection: when the check starts and when it must
## have a cause. Name resolution and the probes share the time between them.
const START_MS := 1000
const DEADLINE_MS := 6000
## A host outside every subnet of this device is known to be elsewhere as soon as the
## probes are done, and is said to be from this long after the selection.
const EARLY_MS := 3000
const PROBE_MS := 4500
## The probes stop this long before the deadline, so that their reply is read in time.
const MARGIN_MS := 100

const GENERIC := "Cannot start a session. Check the address or update the host."

enum State { WAITING, RESOLVING, PROBING, SETTLED }


## One plain TCP connection, to see whether an address takes one.
class Probe:
	var _peer := StreamPeerTCP.new()

	func open(host: String, port: int) -> void:
		_peer.connect_to_host(host, port)

	func status() -> StreamPeerTCP.Status:
		_peer.poll()
		return _peer.get_status()

	func close() -> void:
		_peer.disconnect_from_host()


## What the check, and the address race before it, take from the system, which tests replace.
class Services:
	func now_ms() -> int:
		return Time.get_ticks_msec()

	## Null where the core extension is absent.
	func new_net() -> RefCounted:
		return ClassDB.instantiate(&"CouchNet") as RefCounted if ClassDB.class_exists(&"CouchNet") else null

	func resolve(host: String) -> int:
		return IP.resolve_hostname_queue_item(host)

	func resolve_status(id: int) -> IP.ResolverStatus:
		return IP.get_resolve_item_status(id)

	func resolve_addresses(id: int) -> Array:
		return IP.get_resolve_item_addresses(id)

	func resolve_erase(id: int) -> void:
		IP.erase_resolve_item(id)

	func new_discovery() -> Discovery:
		return Discovery.new()

	func new_probe() -> Probe:
		return Probe.new()


## Name lookups given up while the engine still ran them. Their slots stay taken until it
## is done: a freed one could be reused and then get this lookup's answer.
static var _abandoned: Array[int] = []

var services := Services.new()
var origin: String
## The name of the saved host that was chosen, or "". Only a saved host can have moved.
var saved_name: String

var _state := State.WAITING
var _selected_ms := 0
var _host: String
var _port := 0
var _net: RefCounted
var _resolving := IP.RESOLVER_INVALID_ID
var _discovery: Discovery
var _reply := {}
var _attempt := {}
var _moved := {}
var _failed := false
var _shown := false
var _over := false


## Today's message for a failure that says all there is to say, or "" for one to explain.
static func kept_message(attempt: Dictionary) -> String:
	match str(attempt.get("error", "")):
		"legacy":
			return "Use the previous client or update the host."
		"seat_unavailable":
			return "The host needs a seat choice before joining."
		"unavailable", "refused":
			return ""
		"invalid_offer":
			return GENERIC if attempt.get("isOffer", false) else ""
	return GENERIC


## True for an answer that a game itself gives when it turns a device away or fails,
## so it is no proof that another program is there.
static func game_error(attempt: Dictionary) -> bool:
	var status := int(attempt.get("status", 0))
	return status in [403, 429] or (status >= 500 and status <= 599)


## True when something answered the request, and not with an offer.
static func answered_otherwise(attempt: Dictionary) -> bool:
	if attempt.get("error") in ["refused", "invalid_offer"]:
		return true
	return attempt.get("result") in [HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED,
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED]


## Call once, when the player selects the host. `selected_ms` is that moment on the
## services' clock, when something else ran between it and this call.
func begin(address: String, name_of_saved := "", selected_ms := -1) -> void:
	origin = address
	saved_name = name_of_saved
	_selected_ms = services.now_ms() if selected_ms < 0 else selected_ms
	var authority := origin.get_slice("://", 1)
	var colon := authority.rfind(":")
	_host = authority.left(colon)
	_port = authority.substr(colon + 1).to_int()


func _process(_delta: float) -> void:
	tick()


func tick() -> void:
	if _over or origin.is_empty():
		return
	var elapsed := services.now_ms() - _selected_ms
	if _state == State.WAITING and (elapsed >= START_MS or _failed):
		_start()
	if _state == State.RESOLVING:
		_read_addresses()
	if _state == State.PROBING:
		var reply: Variant = _net.call(&"poll")
		if reply is Dictionary:
			_settle(reply)
	if _state != State.SETTLED and elapsed >= DEADLINE_MS:
		_settle({})
	if _state != State.SETTLED:
		return
	if _failed:
		_over = true
		finished.emit(report())
	elif not _shown:
		var elsewhere := _elsewhere()
		if elapsed >= (EARLY_MS if elsewhere else DEADLINE_MS):
			_shown = true
			var said := report()
			said.elsewhere = elsewhere
			interim.emit(said)


## The attempt ended without an offer. `finished` follows, when the probes are done.
func fail(attempt: Dictionary) -> void:
	_attempt = attempt
	_failed = true
	tick()


## True once the attempt has ended without an offer, with or without a cause yet.
func has_failed() -> bool:
	return _failed


## The attempt succeeded, or nobody waits for its cause any more.
func cancel() -> void:
	_over = true
	_stop()


## `{code, certain, origin, check, attempt}`, with `port` for `other_port` and
## `moved` (`{name, origin}`) for `moved`.
func report() -> Dictionary:
	var code := str(_reply.get("verdict", "unknown"))
	var certain := bool(_reply.get("certain", false))
	var result := {"origin": origin, "check": _reply, "attempt": _attempt}
	if code == "other_port" and origin.begins_with("https://"):
		# Discovery names the unencrypted port, which says nothing about this one.
		certain = _reply.get("facts", {}).get("tcp", {}).get("result") == "refused"
		code = "not_listening" if certain else "unknown"
	var failure: Variant = _attempt.get("result")
	if failure == HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
		code = "tls"
		certain = false
	elif game_error(_attempt):
		code = "game_refused"
		certain = true
	elif answered_otherwise(_attempt):
		code = "not_a_host"
		certain = true
	elif failure == HTTPRequest.RESULT_CANT_RESOLVE and not _host.is_valid_ip_address():
		code = "name_not_found"
		certain = true
	if not _moved.is_empty() and code not in ["reachable", "other_port", "os_denied", "no_network", "tls", "game_refused"]:
		code = "moved"
		certain = false
		result.moved = _moved
	if code == "other_port":
		result.port = int(_reply.get("port", 0))
	result.code = code
	result.certain = certain
	return result


## True when the host is in none of this device's subnets and nothing else explains
## its silence.
func _elsewhere() -> bool:
	if report().code != "other_network":
		return false
	var facts: Dictionary = _reply.get("facts", {})
	var interfaces: Variant = facts.get("interfaces")
	var host := str(facts.get("host", ""))
	if not interfaces is Array or not host.is_valid_ip_address():
		return false
	return not (interfaces as Array).any(func(interface: Dictionary) -> bool:
		var shift := 32 - int(interface.get("prefix", 0))
		return shift < 32 and _number(str(interface.get("address"))) >> shift == _number(host) >> shift)


static func _number(address: String) -> int:
	var number := 0
	for part: String in address.split("."):
		number = number << 8 | part.to_int()
	return number


func _start() -> void:
	_release_abandoned()
	# An IPv6 address has no probe, and a guess would not be the failing address.
	if _host.begins_with("["):
		_settle({})
	elif _host.is_valid_ip_address():
		_probe(_host)
		if origin.begins_with("http://") and not saved_name.is_empty():
			_discovery = services.new_discovery()
			_discovery.host_found.connect(_found)
			add_child(_discovery)
			if _state == State.PROBING:
				_discovery.start()
	else:
		_resolving = services.resolve(_host)
		if _resolving == IP.RESOLVER_INVALID_ID:
			_settle({})
		else:
			_state = State.RESOLVING


func _read_addresses() -> void:
	var status := services.resolve_status(_resolving)
	if status == IP.RESOLVER_STATUS_WAITING:
		return
	var addresses := {}
	if status == IP.RESOLVER_STATUS_DONE:
		for address: String in services.resolve_addresses(_resolving):
			addresses[address] = true
	_drop_resolving()
	if addresses.is_empty():
		_settle({"verdict": "name_not_found", "certain": true})
	elif addresses.size() == 1 and not str(addresses.keys()[0]).contains(":"):
		_probe(str(addresses.keys()[0]))
	else:
		# Which of several addresses failed is not known.
		_settle({})


func _probe(address: String) -> void:
	var left := _selected_ms + DEADLINE_MS - MARGIN_MS - services.now_ms()
	_net = services.new_net()
	var request := {"host": address, "port": _port, "timeoutMs": mini(PROBE_MS, left)}
	if _net == null or left < 100 or not _net.call(&"start", JSON.stringify(request)):
		_settle({})
	else:
		_state = State.PROBING


func _found(info: Dictionary) -> void:
	var advertised: Variant = info.get("name")
	var address: String = HostOrigin.session_origin(str(info.get("origin", "")))
	if not advertised is String or advertised != saved_name or address.is_empty() \
			or address.get_slice("://", 1).get_slice(":", 0) == _host:
		return
	_moved = {"name": saved_name, "origin": address}


func _settle(reply: Dictionary) -> void:
	_reply = reply
	_state = State.SETTLED
	if _discovery != null:
		# The search's own frame comes after this one, and closing it drops what has arrived.
		_discovery.read_replies()
	_stop()


func _drop_resolving() -> void:
	if _resolving == IP.RESOLVER_INVALID_ID:
		return
	if services.resolve_status(_resolving) == IP.RESOLVER_STATUS_WAITING:
		_abandoned.append(_resolving)
	else:
		services.resolve_erase(_resolving)
	_resolving = IP.RESOLVER_INVALID_ID


## Frees the slots of given-up lookups that the engine is done with; their answers are dropped.
func _release_abandoned() -> void:
	for item: int in _abandoned.duplicate():
		if services.resolve_status(item) != IP.RESOLVER_STATUS_WAITING:
			services.resolve_erase(item)
			_abandoned.erase(item)


func _stop() -> void:
	_drop_resolving()
	if _net != null:
		_net.call(&"cancel")
		_net = null
	if _discovery != null:
		_discovery.stop()


func _exit_tree() -> void:
	cancel()
