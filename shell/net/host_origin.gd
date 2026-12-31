extends RefCounted
## Shared validation for advertised and saved HTTP origins.

const ORIGIN_PATTERN: String = r"\Ahttp://(\[[0-9a-fA-F:.]+\]|[\p{L}\p{N}\p{M}_.-]+):0*([0-9]{1,5})/?\z"
# More than a join link needs, in characters. Longer text is something else.
const SCAN_LIMIT: int = 2048
# What a link's list of other addresses follows, and how many it may add to the one in front.
const LIST_MARKER := "#a="
const LIST_LIMIT := 3

static var _origin: RegEx = RegEx.create_from_string(ORIGIN_PATTERN)
# strip_edges() leaves Unicode spaces, which text copied from a page or chat can carry.
static var _outer_space: RegEx = RegEx.create_from_string(r"\A[\s\p{Z}\x{FEFF}]+|[\s\p{Z}\x{FEFF}]+\z")
# Control and direction characters, and U+FFFD, which is what a String holds for a NUL.
static var _unprintable: RegEx = RegEx.create_from_string(r"[\p{Cc}\p{Cf}\x{FFFD}]")
static var _space: RegEx = RegEx.create_from_string(r"[\s\p{Z}]")
# A PC's name of one label. Digits alone and "0x…" are other spellings of an address, which
# the resolver would read as one.
static var _pc_name: RegEx = RegEx.create_from_string(
		r"\A(?!0[xX][0-9a-fA-F]*\z)(?=.*\p{L})[\p{L}\p{N}\p{M}_-]{1,63}\z")


static func normalize(origin: String) -> String:
	var matched: RegExMatch = _origin.search(origin)
	if matched == null:
		return ""
	var port: int = matched.get_string(2).to_int()
	if port < 1 or port > 65535:
		return ""
	var host: String = matched.get_string(1)
	if host.begins_with("[") and not _valid_ipv6(host.substr(1, host.length() - 2)):
		return ""
	return origin.trim_suffix("/")


## Text the player enters may be a whole join link. The address is what follows its
## first `#host=`, undecoded. The link's own site is neither contacted nor checked.
static func entered_address(text: String) -> String:
	var value := _outer_space.sub(text, "", true)
	var marker := value.find("#host=")
	if marker < 0 or not _is_web_link(value):
		return text.strip_edges()
	return value.substr(marker + "#host=".length())


## What the text of a scanned or pasted join link says to connect to: `{"origin": String}`,
## or `{"resolve": String, "port": int}` for a PC's name (one label after `http://`, or one
## ending in `.local`), which the caller resolves and passes to `session_origin` as an
## address, or `{}` when it is neither. A plain HTTP link
## that lists more addresses of the same game adds `"others": Array[String]`, their origins.
## The link's own site is neither contacted nor checked.
static func scanned_address(text: String) -> Dictionary:
	if text.length() > SCAN_LIMIT:
		return {}
	var value := _outer_space.sub(text, "", true)
	if _unprintable.search(value) != null:
		return {}
	# A code that is one bare word is no join link, this one included.
	if value.trim_suffix("/").to_lower() == "localhost":
		return {}
	if _is_web_link(value):
		if value.contains("#host="):
			return _target(entered_address(value))
		var named := _query_values(value, "h")
		# With none or several, the link is read as an address, which takes no query.
		if named.size() == 1:
			return _target(_percent_decoded(named[0]))
		var marker := value.find(LIST_MARKER)
		if marker >= 0 and value.begins_with("http://"):
			return _listed(value.left(marker), value.substr(marker + LIST_MARKER.length()))
	return _target(value)


## What an address that the player typed names, as `scanned_address` gives it. Here a name of
## one label needs no `http://`.
static func typed_address(address: String) -> Dictionary:
	return _target(address, true)


## The other addresses that a `scanned_address` result lists, as a list that may be empty.
static func listed_others(target: Dictionary) -> Array[String]:
	var others: Array[String] = []
	others.assign(target.get("others", []))
	return others


static func session_origin(address: String) -> String:
	var authority := _authority(address)
	if authority.is_empty():
		return ""
	if address.begins_with("https://"):
		return "https://" + authority
	var host := authority.get_slice(":", 0)
	if not _http_ipv4(host):
		return ""
	return "http://%s:%d" % [host, authority.get_slice(":", 1).to_int()]


## The `host:port` of an address with or without its scheme, or "" when it has none. Without
## HTTPS, `localhost` is 127.0.0.1.
static func _authority(address: String) -> String:
	var authority := address.trim_suffix("/")
	var default_port := 13337
	if address.begins_with("https://"):
		authority = authority.trim_prefix("https://")
		default_port = 443
	elif address.begins_with("http://"):
		authority = authority.trim_prefix("http://")
		default_port = 80
	if authority.is_empty() or authority.contains("/"):
		return ""
	if not authority.contains(":") or authority.ends_with("]"):
		authority += ":%d" % default_port
	if not address.begins_with("https://") and authority.get_slice(":", 0).to_lower() == "localhost":
		authority = "127.0.0.1" + authority.substr("localhost".length())
	return "" if normalize("http://" + authority).is_empty() else authority


static func _target(address: String, typed := false) -> Dictionary:
	var origin := session_origin(address)
	if not origin.is_empty():
		return {"origin": origin}
	# HTTP takes addresses only, so a name has to become one first.
	var authority := "" if address.begins_with("https://") else _authority(address)
	var host := authority.get_slice(":", 0)
	var labels := host.split(".")
	var named := false
	if labels.size() == 1:
		named = (typed or address.begins_with("http://")) and _pc_name.search(host) != null
	else:
		named = host.length() <= 253 and not labels.has("") and labels[-1].to_lower() == "local"
	if not named:
		return {}
	return {"resolve": host, "port": authority.get_slice(":", 1).to_int()}


## A link with a list. A list with anything wrong in it is ignored as a whole, and the link
## reads without it. An IPv4 address in front that HTTP does not allow, such as a VPN's,
## gives way to the list's first and is never used.
static func _listed(front: String, list: String) -> Dictionary:
	var target := _target(front)
	var authority := _authority(front)
	var host := authority.get_slice(":", 0)
	if target.is_empty() and not _ipv4(host):
		return {}
	var others := _list_origins(list, host, authority.get_slice(":", 1).to_int())
	if others.is_empty():
		return target
	if target.is_empty():
		target = {"origin": others.pop_front()}
	if not others.is_empty():
		target.others = others
	return target


## The origins that a list adds to the host in front; none when it is malformed.
static func _list_origins(list: String, front: String, port: int) -> Array[String]:
	var origins: Array[String] = []
	for host: String in list.split(","):
		if not _home_ipv4(host):
			return []
		var origin := "http://%s:%d" % [host, port]
		if host != front and origin not in origins:
			origins.append(origin)
	if origins.size() > LIST_LIMIT:
		return []
	return origins


static func _is_web_link(value: String) -> bool:
	var scheme := value.left(8).to_lower()
	return scheme.begins_with("http://") or scheme == "https://"


static func _query_values(link: String, key: String) -> PackedStringArray:
	var head := link.get_slice("#", 0)
	var start := head.find("?")
	var values := PackedStringArray()
	if start < 0:
		return values
	for pair: String in head.substr(start + 1).split("&"):
		if pair.get_slice("=", 0) == key:
			values.append(pair.substr(key.length() + 1))
	return values


# `String.uri_decode` drops some lowercase escapes and reads "+" as a space. The value is
# decoded here into bytes, which have to be UTF-8 for a name a link could hold. "" refuses it.
static func _percent_decoded(value: String) -> String:
	var parts := value.split("%")
	var bytes := parts[0].to_utf8_buffer()
	for part: String in parts.slice(1):
		var digits := part.left(2)
		# The engine's hex check also takes a sign.
		if digits.length() != 2 or digits[0] in "+-" or not digits.is_valid_hex_number():
			return ""
		bytes.append(digits.hex_to_int())
		bytes.append_array(part.substr(2).to_utf8_buffer())
	if not _well_formed_utf8(bytes):
		return ""
	var decoded := bytes.get_string_from_utf8()
	# The decoder drops a leading byte order mark, which the checks below would not see.
	if decoded.to_utf8_buffer() != bytes or _unprintable.search(decoded) != null \
			or _space.search(decoded) != null:
		return ""
	return decoded


## Strict UTF-8 without NUL. The engine's decoder logs an error for bytes that are not.
static func _well_formed_utf8(bytes: PackedByteArray) -> bool:
	var pending := 0
	# The range of the next continuation byte, narrowed after some lead bytes to rule out
	# overlong forms, surrogates and code points above U+10FFFF.
	var low := 0x80
	var high := 0xbf
	for byte: int in bytes:
		if pending > 0:
			if byte < low or byte > high:
				return false
			pending -= 1
			low = 0x80
			high = 0xbf
		elif byte >= 0xc2 and byte <= 0xdf:
			pending = 1
		elif byte >= 0xe0 and byte <= 0xef:
			pending = 2
			low = 0xa0 if byte == 0xe0 else 0x80
			high = 0x9f if byte == 0xed else 0xbf
		elif byte >= 0xf0 and byte <= 0xf4:
			pending = 3
			low = 0x90 if byte == 0xf0 else 0x80
			high = 0x8f if byte == 0xf4 else 0xbf
		elif byte == 0 or byte >= 0x80:
			return false
	return pending == 0


## A dotted quad as it is written one way only.
static func _ipv4(host: String) -> bool:
	var octets := host.split(".")
	if octets.size() != 4:
		return false
	for octet: String in octets:
		if octet.length() > 3:
			return false
		var value := octet.to_int()
		if value < 0 or value > 255 or str(value) != octet:
			return false
	return true


## An address that plain HTTP is allowed to: a home network's, loopback, or one in
## 100.64.0.0/10, which VPNs such as Tailscale hand out.
static func _http_ipv4(host: String) -> bool:
	return _home_ipv4(host) or vpn_address(host)


## An address in 100.64.0.0/10. A host there need not be on this device's network.
static func vpn_address(host: String) -> bool:
	return _ipv4(host) and host.get_slice(".", 0) == "100" and host.get_slice(".", 1).to_int() in range(64, 128)


## A home network's address or loopback, the only kind that a link's list may hold.
static func _home_ipv4(host: String) -> bool:
	if not _ipv4(host):
		return false
	var octets := host.split(".")
	return octets[0] == "10" or (octets[0] == "172" and octets[1].to_int() in range(16, 32)) \
		or host.begins_with("192.168.") or host.begins_with("169.254.") or host == "127.0.0.1"


static func from_address(address: String) -> String:
	var authority: String = address.strip_edges()
	var port_start: int = authority.rfind(":")
	if authority.begins_with("[") and port_start < authority.rfind("]"):
		port_start = -1
	var host: String = authority if port_start < 0 else authority.left(port_start)
	var port: String = "13337" if port_start < 0 else authority.substr(port_start + 1)
	if host.trim_prefix("[").trim_suffix("]").length() > 253 or port.length() > 5:
		return ""
	return normalize("http://%s:%s" % [host, port])


static func _valid_ipv6(host: String) -> bool:
	var compressed: int = host.find("::")
	if compressed != host.rfind("::") or host.contains(":::"):
		return false
	if (host.begins_with(":") and not host.begins_with("::")) \
			or (host.ends_with(":") and not host.ends_with("::")):
		return false
	var groups: PackedStringArray = host.split(":", false)
	var count: int = groups.size()
	if host.contains("."):
		var ipv4: String = groups[-1]
		if not host.ends_with(ipv4) or not ipv4.is_valid_ip_address() or not ipv4.contains("."):
			return false
		groups.resize(groups.size() - 1)
		count += 1
	for group: String in groups:
		if group.length() > 4 or not group.is_valid_hex_number():
			return false
	return count < 8 if compressed >= 0 else count == 8
