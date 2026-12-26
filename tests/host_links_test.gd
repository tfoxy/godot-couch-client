extends SceneTree

const HostOrigin = preload("res://net/host_origin.gd")
const LAN: String = "http://192.168.1.5:13337"

var _failures: int = 0
var _passed: int = 0


func _initialize() -> void:
	_check_forms()
	_check_refused()
	_check_pasted_links()
	print("Host links: %d passed, %d failed" % [_passed, _failures])
	quit(1 if _failures > 0 else 0)


func _check_forms() -> void:
	var lan := {"origin": LAN}
	var secure := {"origin": "https://192.168.1.5:13337"}
	var named := {"origin": "https://name.example:13337"}
	var local := {"resolve": "some-pc.local", "port": 13337}
	for row: Array in [
		# The host's own page.
		[LAN + "/", lan], [LAN, lan], ["192.168.1.5", lan], [" \u00a0%s/\r\n" % LAN, lan],
		# An HTTPS host.
		["https://192.168.1.5:13337/", secure], ["https://name.example:13337/", named],
		["https://name.example/", {"origin": "https://name.example:443"}],
		["https://some-pc.local:13337/", {"origin": "https://some-pc.local:13337"}],
		# A client page that names the host after `#host=`.
		["https://client.example/#host=" + LAN, lan],
		["https://client.example/#host=some-pc.local:13337", local],
		# A site page that names the host in `h`.
		["https://site.example/?h=192.168.1.5:13337", lan],
		["http://site.example/?h=192.168.1.5", lan],
		["HTTPS://site.example/?h=192.168.1.5", lan],
		["https://site.example/join/?f=abc&h=192.168.1.5:13337&x", lan],
		["https://site.example/?h=192.168.1.5&f=a%00b&H=10.0.0.1&hh=10.0.0.2", lan],
		["https://site.example/?h=192.168.1.5#h=10.0.0.1", lan],
		["https://site.example/?h=http://192.168.1.5:13337/", lan],
		["https://site.example/?h=http%3A%2F%2F192.168.1.5%3A13337", lan],
		["https://site.example/?h=http%3a%2f%2f192.168.1.5%3a13337%2f", lan],
		["https://site.example/?h=https%3A%2F%2Fname.example%3A13337", named],
		["https://site.example/?h=some-pc.local:13337", local],
		["https://site.example/?h=caf%C3%A9.local%3A13337", {"resolve": "café.local", "port": 13337}],
		["https://site.example/?h=https%3A%2F%2Fcaf%C3%A9.example%3A13337",
			{"origin": "https://café.example:13337"}],
		# A local name, which the caller resolves.
		["http://some-pc.local:13337/", local], ["some-pc.local", local],
		["http://some-pc.local", {"resolve": "some-pc.local", "port": 80}],
		["http://Some-PC.LOCAL:8080/", {"resolve": "Some-PC.LOCAL", "port": 8080}],
	]:
		var result: Dictionary = HostOrigin.scanned_address(row[0])
		_check(result == row[1], "reads '%s', got %s" % [row[0], result])


func _check_refused() -> void:
	var site := "https://site.example/?h="
	var long_key := site + "192.168.1.5&f=" + "a".repeat(4096)
	for text: String in [
		# A public or named host over HTTP.
		"http://203.0.113.9:13337", site + "203.0.113.9:13337", site + "name.example:13337",
		site + "http%3A%2F%2F203.0.113.9%3A13337", "http://name.example:13337/",
		"https://client.example/#host=http://203.0.113.9:13337",
		# Not one `h`.
		site + "192.168.1.5&h=192.168.1.5", site + "192.168.1.5&h=10.0.0.1", site + "192.168.1.5&h",
		# An empty or unreadable value.
		site, "https://site.example/?h", "https://site.example/?f=1", "https://site.example/?x=%s" % LAN,
		"https://site.example/#?h=192.168.1.5", "https://client.example/#host=",
		# Decoded once only, into well-formed UTF-8 without spaces or unprintable characters.
		site + "http%253A%252F%252F192.168.1.5", site + "192.168.1.5%", site + "192.168.1.5%2",
		site + "192.168.1.%zz", site + "192.168.1.5%-1", site + "192.168.1.5%00",
		site + "192.168.1.5%0A", site + "192.168.1.5%20", site + "name%E2%80%AE.local", site + "%FF.local",
		site + "192.168.1.5%+1", site + "192.168.1.5%+f", site + "caf%C3.local", site + "%C0%AE.local",
		site + "%ED%A0%80.local", site + "%EF%BF%BD.local", site + "%EF%BB%BF192.168.1.5",
		# User info.
		"http://user@192.168.1.5:13337/", "https://user:pass@name.example/", "http://user@some-pc.local/",
		site + "user@192.168.1.5", site + "user%40192.168.1.5", "https://client.example/#host=user@192.168.1.5",
		# Other schemes.
		"ws://192.168.1.5:13337", "ftp://192.168.1.5/", "file:///etc/hosts", "javascript:alert(1)",
		"javascript://192.168.1.5/?h=192.168.1.5", site + "javascript:alert(1)", site + "ws://192.168.1.5",
		"site.example/?h=192.168.1.5",
		# A link inside a link, a path or a query.
		site + site + "192.168.1.5", "https://client.example/#host=" + site + "192.168.1.5",
		LAN + "/path", LAN + "/?x=1", "http://some-pc.local/path",
		# Names that only look local.
		"http://local:13337", "http://.local", "http://a..local", "http://some-pc.local.",
		"http://some-pc.local.example", "http://somepclocal", "http://%s.local" % "a".repeat(254),
		"http://some-pc.local:0", "http://some-pc.local:65536",
		# Too long, or with characters a link does not have. A NUL reaches a String as U+FFFD.
		long_key, "a".repeat(4096), " ".repeat(4096) + LAN,
		site + "192.168.1.5&f=\ufffd", LAN + "\ufffd", site + "192.168.1.5&f=\u202e",
		"https://client\u2066.example/#host=192.168.1.5", "http://some-pc\u200f.local",
		site + "192.168.1.5&f=a\nb", site + "192.168.1.5\t&f=1",
		# Codes that are not links.
		"WIFI:T:WPA;S:Living room;P:secret;;", "MECARD:N:Doe,Sam;URL:%s;;" % LAN,
		"BEGIN:VCARD\nVERSION:3.0\nFN:Sam Doe\nURL:%s\nEND:VCARD" % LAN, "12345678", "", "   ",
	]:
		var result: Dictionary = HostOrigin.scanned_address(text)
		_check(result == {}, "refuses '%s', got %s" % [text.left(80).c_escape(), result])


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


func _check(passed: bool, label: String) -> void:
	if passed:
		_passed += 1
	else:
		_failures += 1
		push_error("FAIL: " + label)
