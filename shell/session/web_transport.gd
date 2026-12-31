extends RefCounted
## How an attempt carries the picture and files when its host offers WebTransport:
## whether to ask for it, the address and connection ID prefix, the wait for the
## connection, the hosts that did not open one and what the player is told. Control
## stays on its WebSocket, and the relay is what every failure goes back to.

## The name lookup and the connect together.
const Texts = preload("res://shell/ui/texts.gd")

const WAIT_MS := 3000
const PREFIX_DOMAIN := "couch-webtransport/1:"
static var UNVERIFIED := Texts.t("session.the_picture_and_files_are_encrypted_but")

## The adapter's class. A receiver without it cannot connect this way.
static var adapter_class := &"RsWebTransport"
## The note of each origin whose connection did not open, until the app restarts.
static var _failed := {}
## Lookups given up while the engine still ran them. Their slots stay taken until it is
## done: a freed one could be reused and then get this lookup's answer.
static var _abandoned: Array[int] = []

## What the player reads for as long as it applies.
var note := ""
## From a usable descriptor until the connection opens or is given up.
var waiting := false
var port := 0
var _origin := ""
var _hashes: Array = []
var _prefix := ""
var _address := ""
var _until := 0
var _lookup := IP.RESOLVER_INVALID_ID


## Whether to say in the offer's answer that this shell can connect to `origin`.
static func asks(origin: String) -> bool:
	_release_abandoned()
	if OS.get_environment("COUCHCLIENT_WEBTRANSPORT") == "0" or _failed.has(origin):
		return false
	# The adapter library is not loaded by itself, and its class is not there before it is.
	return RsRustApplier.load_core(RsRustApplier.DEFAULT_EXTENSION).is_empty() \
			and ClassDB.class_exists(adapter_class)


static func remembered(origin: String) -> String:
	return _failed.get(origin, "")


## The host reads it from a connection's first packets, to tell whose stream they are.
static func prefix_of(route: String) -> String:
	return (PREFIX_DOMAIN + route).sha256_text().left(32)


## Takes up the endpoint of a descriptor from `origin`. False leaves the stream to the relay.
func begin(descriptor: Dictionary, origin: String) -> bool:
	var endpoint: Variant = descriptor.get("webTransport")
	if not endpoint is Dictionary:
		return false
	_origin = origin
	port = int(endpoint.port)
	_hashes = endpoint.certificateHashes
	_prefix = prefix_of(str(descriptor.resourceBase).get_file())
	_until = Time.get_ticks_msec() + WAIT_MS
	waiting = true
	# Only the host the player joined is connected to, never one that the host names.
	var joined := origin.get_slice("://", 1).left(origin.get_slice("://", 1).rfind(":"))
	if joined.is_valid_ip_address() and joined.contains("."):
		_address = joined
	elif not joined.begins_with("["):
		_lookup = _resolve(joined)
	return true


## "wait" while the name is looked up, "found", or "none" when there is no IPv4
## address in time.
func lookup() -> String:
	if Time.get_ticks_msec() >= _until:
		return "none"
	if not _address.is_empty():
		return "found"
	if _lookup == IP.RESOLVER_INVALID_ID:
		return "none"
	var answer: Array = _answer(_lookup)
	if answer.is_empty():
		return "wait"
	_forget_lookup()
	_address = answer[0]
	return "found" if not _address.is_empty() else "none"


func time_left() -> int:
	return maxi(_until - Time.get_ticks_msec(), 1)


## Sets the client up to connect within `limit` milliseconds, and returns the
## descriptor it connects with.
func prepare(client: RsLiveClient, relay: Dictionary, limit: int) -> Dictionary:
	client.use_web_transport = true
	client.connection_id_prefix = _prefix
	client.connect_timeout_ms = limit
	return relay.merged({"webTransport": {"url": "https://%s:%d/render-stream" % [_address, port],
		"certificateHashes": _hashes}})


## Where the sound track of the stream set up by `prepare` connects.
func audio_track() -> Dictionary:
	return {"url": "https://%s:%d/render-stream?protocol=render-stream-audio.1" % [_address, port],
		"hashes": ",".join(PackedStringArray(_hashes)), "prefix": _prefix}


func opened() -> void:
	waiting = false
	var words := PackedStringArray()
	# Over HTTP the certificate's hashes arrived in the clear.
	if _origin.begins_with("http://"):
		words.append(UNVERIFIED)
	if port != _origin.get_slice(":", _origin.get_slice_count(":") - 1).to_int():
		words.append(Texts.t("session.udp_port", {"port": port}))
	note = Texts.sentences(words)


## The connection did not open: `outcome` is the client's, or "failed".
func missed(outcome: String) -> void:
	cancel()
	var what := Texts.t("session.udp_no_answer", {"port": port}) if outcome == "no_answer" else Texts.t("session.udp_failed", {"port": port})
	note = what + (Texts.t("session.using_the_host_s_https_connection") if _origin.begins_with("https://")
			else Texts.t("session.using_the_unencrypted_connection"))
	_failed[_origin] = note


func cancel() -> void:
	waiting = false
	_forget_lookup()


func _forget_lookup() -> void:
	if _lookup != IP.RESOLVER_INVALID_ID:
		if _answer(_lookup).is_empty():
			_abandon(_lookup)
		else:
			_erase(_lookup)
		_lookup = IP.RESOLVER_INVALID_ID


# The engine's resolver works on its own thread. Tests stand in for it here.
func _resolve(name: String) -> int:
	return IP.resolve_hostname_queue_item(name, IP.TYPE_IPV4)


## Empty while the lookup runs, else one address, "" for none.
func _answer(item: int) -> Array:
	match IP.get_resolve_item_status(item):
		IP.RESOLVER_STATUS_WAITING:
			return []
		IP.RESOLVER_STATUS_DONE:
			return [IP.get_resolve_item_address(item)]
	return [""]


func _erase(item: int) -> void:
	IP.erase_resolve_item(item)


func _abandon(item: int) -> void:
	_abandoned.append(item)


static func _release_abandoned() -> void:
	for item: int in _abandoned.duplicate():
		if IP.get_resolve_item_status(item) != IP.RESOLVER_STATUS_WAITING:
			IP.erase_resolve_item(item)
			_abandoned.erase(item)
