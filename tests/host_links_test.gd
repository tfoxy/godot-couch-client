extends SceneTree

const HostOrigin = preload("res://net/host_origin.gd")
const LAN: String = "http://192.168.1.5:13337"

var _failures: int = 0
var _passed: int = 0


func _initialize() -> void:
	_check_scan_links()
	_check_pasted_links()
	_check_typed_names()
	print("Host links: %d passed, %d failed" % [_passed, _failures])
	quit(1 if _failures > 0 else 0)


## The shared vectors, which the web client runs too.
func _check_scan_links() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/scan-links.json"))
	for vector: Dictionary in vectors.cases:
		var expected: Dictionary = {} if vector.result == null else vector.result
		# JSON numbers are floats.
		if expected.has("port"):
			expected.port = int(expected.port)
		var text := _text(vector)
		var result: Dictionary = HostOrigin.scanned_address(text)
		_check(result == expected, "reads '%s' as %s, got %s" % [text.left(80).c_escape(), expected, result])
	_check(vectors.cases.size() > 100, "scan link vectors loaded")


func _text(vector: Dictionary) -> String:
	if vector.has("input"):
		return vector.input
	var text := ""
	for part: Variant in vector.parts:
		text += part if part is String else String(part[0]).repeat(int(part[1]))
	return text


## A scanned link reads as the same text does in the address box, except a site link.
func _check_pasted_links() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/links.json"))
	var site_links := 0
	for vector: Dictionary in vectors.cases:
		var pasted := HostOrigin.session_origin(HostOrigin.entered_address(vector.input))
		var scanned: String = HostOrigin.scanned_address(vector.input).get("origin", "")
		if "?h=" in vector.input:
			site_links += 1
			_check(vector.origin == null and pasted.is_empty() and scanned == LAN,
				"only a scan reads the site link '%s'" % vector.input)
		else:
			_check(scanned == pasted and pasted.is_empty() == (vector.origin == null),
				"scan and paste agree on '%s'" % vector.input)
	_check(vectors.cases.size() > 20 and site_links == 1, "link vectors loaded")


## Text that the app looks up and the web client, which cannot, refuses.
func _check_typed_names() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/links.json"))
	for vector: Dictionary in vectors.names:
		var expected: Dictionary = {} if vector.result == null else vector.result
		if expected.has("port"):
			expected.port = int(expected.port)
		var result: Dictionary = HostOrigin.typed_address(vector.input)
		_check(result == expected, "types '%s' as %s, got %s" % [vector.input.c_escape(), expected, result])
		_check(HostOrigin.session_origin(vector.input).is_empty(), "'%s' is no address" % vector.input.c_escape())
	_check(vectors.names.size() > 20, "name vectors loaded")


func _check(passed: bool, label: String) -> void:
	if passed:
		_passed += 1
	else:
		_failures += 1
		push_error("FAIL: " + label)
