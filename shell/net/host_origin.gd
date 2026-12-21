extends RefCounted
## Shared validation for advertised and saved HTTP origins.

const ORIGIN_PATTERN: String = r"\Ahttp://(\[[0-9a-fA-F:.]+\]|[\p{L}\p{N}\p{M}_.-]+):0*([0-9]{1,5})/?\z"

static var _origin: RegEx = RegEx.create_from_string(ORIGIN_PATTERN)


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


static func session_origin(address: String) -> String:
	var authority: String = address.trim_suffix("/").trim_prefix("https://")
	if not address.begins_with("https://") or authority.is_empty() or authority.contains("/"):
		return ""
	if not authority.contains(":") or authority.ends_with("]"):
		authority += ":443"
	var checked: String = normalize("http://" + authority)
	if checked.is_empty():
		return ""
	return "https://" + checked.trim_prefix("http://")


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
