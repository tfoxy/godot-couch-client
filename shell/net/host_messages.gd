extends RefCounted
## The datagrams between a client and a host, as `docs/discovery.md` defines them. Each
## decoder returns `{}` for a message it refuses, and ignores fields it does not know.

const JsonDocument = preload("json_document.gd")
const HostOrigin = preload("host_origin.gd")
const REPLY_TYPE := "couchcoop-host"
const ANNOUNCE_TYPE := "couchcoop-announce"
const TROUBLE_TYPE := "couchcoop-trouble"
# Each code point can use up to 12 bytes as an escaped surrogate pair.
const MAX_REPLY_BYTES := 16 * 1024
## Announcements and trouble messages are shorter than 512 bytes.
const MAX_SHORT_BYTES := 511
const TROUBLE_CODES: Array[String] = ["timeout", "refused"]

static var _id: RegEx = RegEx.create_from_string(r"\A[0-9a-f]{32}\z")


## `{"host", "port", "url", "name", "origin"}`, and `id` when the reply has a valid one.
static func decode_reply(bytes: PackedByteArray) -> Dictionary:
	var reply := _message(bytes, REPLY_TYPE, MAX_REPLY_BYTES)
	if not reply.has("url") or not reply.has("name"):
		return {}
	var url: Variant = reply["url"]
	var advisory_name: Variant = reply["name"]
	if not _valid_advisory(url) or not _valid_advisory(advisory_name):
		return {}
	var origin := _origin(reply.get("host"), reply.get("port"))
	if origin.is_empty():
		return {}
	var info := {
		"host": reply.host, "port": int(reply.port), "url": url, "name": advisory_name,
		"origin": origin,
	}
	# A reply without a usable `id` still names a host.
	if valid_id(reply.get("id")):
		info.id = reply.id
	return info


## `{"host", "port", "name", "origin", "id"}` for an announcement that came from `source`,
## the address of the datagram's sender. One that names another address is refused.
static func decode_announcement(bytes: PackedByteArray, source: String) -> Dictionary:
	var message := _message(bytes, ANNOUNCE_TYPE, MAX_SHORT_BYTES)
	if not valid_id(message.get("id")) or not message.has("name") \
			or not _valid_advisory(message["name"]):
		return {}
	var origin := _origin(message.get("host"), message.get("port"))
	if origin.is_empty() or message.host != source:
		return {}
	return {
		"host": message.host, "port": int(message.port), "name": message["name"],
		"origin": origin, "id": message.id,
	}


## The message that tells a host of a failed connection, or no bytes when a value is not
## one the contract allows.
static func encode_trouble(id: String, port: int, code: String) -> PackedByteArray:
	if not valid_id(id) or port < 1 or port > 65535 or code not in TROUBLE_CODES:
		return PackedByteArray()
	return ('{"t":"%s","v":1,"id":"%s","port":%d,"code":"%s"}'
		% [TROUBLE_TYPE, id, port, code]).to_utf8_buffer()


## `{"id", "port", "code"}`, as a host reads a trouble message.
static func decode_trouble(bytes: PackedByteArray) -> Dictionary:
	var message := _message(bytes, TROUBLE_TYPE, MAX_SHORT_BYTES)
	var port: Variant = message.get("port")
	var code: Variant = message.get("code")
	if not valid_id(message.get("id")) or not _valid_port(port) \
			or not code is String or code not in TROUBLE_CODES:
		return {}
	return {"id": message.id, "port": int(port), "code": code}


## The object in a datagram of `type` and version 1, or `{}`.
static func _message(bytes: PackedByteArray, type: String, limit: int) -> Dictionary:
	if bytes.size() > limit:
		return {}
	var data: Variant = JsonDocument.parse(bytes, true)
	if not data is Dictionary:
		return {}
	var message: Dictionary = data
	var message_type: Variant = message.get("t")
	var version: Variant = message.get("v")
	if not message_type is String or message_type != type or not version is float or version != 1.0:
		return {}
	return message


## The HTTP origin of an advertised host and port, or "".
static func _origin(host: Variant, port: Variant) -> String:
	if not _valid_port(port) or not host is String or host.is_empty() or host.length() > 253:
		return ""
	var authority: String = host
	if authority.contains(":") and not (authority.begins_with("[") and authority.ends_with("]")):
		authority = "[%s]" % authority
	return HostOrigin.normalize("http://%s:%d" % [authority, int(port)])


static func _valid_port(port: Variant) -> bool:
	return port is float and port >= 1 and port <= 65535


## True for a host identifier as the contract writes it.
static func valid_id(id: Variant) -> bool:
	return id is String and _id.search(id) != null


static func _valid_advisory(value: Variant) -> bool:
	return value == null or (value is String and value.length() <= 512)
