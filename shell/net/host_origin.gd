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
