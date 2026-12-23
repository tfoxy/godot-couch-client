extends RefCounted
## Shared validation for advertised and saved HTTP origins.

const ORIGIN_PATTERN: String = r"\Ahttp://(\[[0-9a-fA-F:.]+\]|[\p{L}\p{N}\p{M}_.-]+):0*([0-9]{1,5})/?\z"

static var _origin: RegEx = RegEx.create_from_string(ORIGIN_PATTERN)
# strip_edges() leaves Unicode spaces, which text copied from a page or chat can carry.
static var _outer_space: RegEx = RegEx.create_from_string(r"\A[\s\p{Z}\x{FEFF}]+|[\s\p{Z}\x{FEFF}]+\z")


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
	var scheme := value.left(8).to_lower()
	if marker < 0 or not (scheme.begins_with("http://") or scheme == "https://"):
		return text.strip_edges()
	return value.substr(marker + "#host=".length())


static func session_origin(address: String) -> String:
	var secure := address.begins_with("https://")
	var authority := address.trim_suffix("/")
	var default_port := 13337
	if secure:
		authority = authority.trim_prefix("https://")
		default_port = 443
	elif address.begins_with("http://"):
		authority = authority.trim_prefix("http://")
		default_port = 80
	if authority.is_empty() or authority.contains("/"):
		return ""
	if not authority.contains(":") or authority.ends_with("]"):
		authority += ":%d" % default_port
	if normalize("http://" + authority).is_empty():
		return ""
	if secure:
		return "https://" + authority
	var host := authority.get_slice(":", 0)
	if not _local_ipv4(host):
		return ""
	return "http://%s:%d" % [host, authority.get_slice(":", 1).to_int()]


static func _local_ipv4(host: String) -> bool:
	var octets := host.split(".")
	if octets.size() != 4:
		return false
	for octet: String in octets:
		if octet.length() > 3:
			return false
		var value := octet.to_int()
		if value < 0 or value > 255 or str(value) != octet:
			return false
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
