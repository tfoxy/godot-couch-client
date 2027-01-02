extends SceneTree

const SavedHosts = preload("res://net/saved_hosts.gd")
const HOSTS_PATH: String = "user://session-hosts.json"
const FIRST: String = "http://127.0.0.1:13337"
const SECOND: String = "https://[2001:db8::1]:13338"

var _failures: int = 0
var _passed: int = 0


func _initialize() -> void:
	if "--limited-write" in OS.get_cmdline_user_args():
		_check_limited_write()
		_finish()
		return

	var hosts: SavedHosts = SavedHosts.new()
	_check(hosts.list().is_empty(), "missing saved-hosts file loads as an empty list")
	hosts.remember(FIRST + "/", "First")
	hosts.remember(SECOND, "Second")
	hosts.remember(FIRST, "Renamed")
	var entries: Array[Dictionary] = hosts.list()
	_check(entries.size() == 2 and entries[0].origin == FIRST and entries[0].name == "Renamed"
		and entries[0].last_used_unix > 0 and entries[1].origin == SECOND
		and SavedHosts.new().list() == entries, "normalize trailing slash and persist most-recent-first order")

	var refused: Array[String] = [
		"", "http://lan-host:13337", "http://lan-host", "https://:13337", "https://lan-host:0",
		"https://lan-host:65536", "https://lan-host:+13337", "https://lan-host:13337/start",
		"https://lan-host:13337//", "https://user@lan-host:13337", "https://lan-host:13337?key=value",
		"https://lan-host:13337#fragment", "https://bad host:13337", "https://2001:db8::1:13337",
		"https://[lan-host]:13337", "https://[:]:13337", "https://[1::2::3]:13337",
		"https://lan-host:13337\n",
	]
	for origin: String in refused:
		hosts.remember(origin, "Refused")
	_check(hosts.list() == entries and SavedHosts.new().list() == entries, "refuse invalid origins")

	hosts.forget(FIRST + "/")
	entries = hosts.list()
	_check(entries.size() == 1 and entries[0].origin == SECOND
		and SavedHosts.new().list() == entries, "forget a normalized origin and persist removal")
	var long_label: String = "é".repeat(512)
	for port: int in range(13000, 13021):
		hosts.remember("https://lan-host:%d" % port, long_label)
	entries = hosts.list()
	_check(entries.size() == 20 and entries[0].origin == "https://lan-host:13020"
		and entries[19].origin == "https://lan-host:13001"
		and FileAccess.get_file_as_bytes(HOSTS_PATH).size() > 16384 and SavedHosts.new().list() == entries,
		"cap the list at 20 and reload it even above the discovery packet limit")

	var blocked: Error = DirAccess.make_dir_absolute(HOSTS_PATH + ".tmp")
	hosts.remember(FIRST, "Blocked")
	_check(blocked == OK and hosts.list() == entries and SavedHosts.new().list() == entries,
		"keep the previous list if the temporary file cannot be written")
	DirAccess.remove_absolute(HOSTS_PATH + ".tmp")

	var wrote_corrupt_file: bool = _write_corrupt_file()
	hosts = SavedHosts.new()
	_check(wrote_corrupt_file and hosts.list().is_empty(), "corrupt file loads as an empty list")
	hosts.remember(SECOND, "Recovered")
	entries = SavedHosts.new().list()
	_check(entries.size() == 1 and entries[0].origin == SECOND and entries[0].name == "Recovered",
		"rewrite a corrupt file on the next change")

	var moved: Error = DirAccess.rename_absolute(HOSTS_PATH, HOSTS_PATH + ".bak")
	hosts = SavedHosts.new()
	_check(moved == OK and hosts.list() == entries, "load the previous file after an interrupted replacement")
	hosts.remember(FIRST, "New")
	entries = SavedHosts.new().list()
	_check(entries.size() == 2 and entries[0].origin == FIRST and entries[1].origin == SECOND,
		"complete a later replacement after recovery")

	var data: DirAccess = DirAccess.open("user://")
	_check(data != null and Array(data.get_files()) == ["session-hosts.json"]
		and not FileAccess.file_exists(HOSTS_PATH + ".tmp"), "atomic replacement leaves only session-hosts.json")
	_check_control_names(hosts)
	_check_identifiers()
	_check_session_origins()
	_finish()


## The saved list takes what session connections take.
func _check_session_origins() -> void:
	DirAccess.remove_absolute(HOSTS_PATH)
	var hosts := SavedHosts.new()
	hosts.remember("http://localhost:13337", "This PC")
	hosts.remember("http://100.86.76.72:13337", "Over the VPN")
	hosts.remember("http://25.0.0.7:13337", "Refused")
	hosts.remember("http://my-pc:13337", "Refused")
	var origins: Array = SavedHosts.new().list().map(func(entry: Dictionary) -> String: return entry.origin)
	_check(origins == ["http://100.86.76.72:13337", "http://127.0.0.1:13337"],
		"saves a 100.64 address, and localhost as 127.0.0.1: %s" % [origins])
	hosts.forget("http://localhost:13337")
	_check(SavedHosts.new().list().size() == 1, "forgets localhost by the address it was saved as")


## The identifier is an added field: files without it and readers without it both go on.
func _check_identifiers() -> void:
	const ID := "0123456789abcdef0123456789abcdef"
	const OTHER := "ffffffffffffffffffffffffffffffff"
	var old := '[{"origin":"%s","name":"First","last_used_unix":200},' % FIRST \
		+ '{"origin":"%s","name":"Second","last_used_unix":100}]\n' % SECOND
	_write(old)
	var hosts := SavedHosts.new()
	_check(hosts.list() == [{"origin": FIRST, "name": "First", "last_used_unix": 200},
		{"origin": SECOND, "name": "Second", "last_used_unix": 100}]
		and FileAccess.get_file_as_string(HOSTS_PATH) == old,
		"a file without identifiers loads unchanged: %s" % [hosts.list()])

	hosts.remember(FIRST, "First", ID)
	var written: Array = JSON.parse_string(FileAccess.get_file_as_string(HOSTS_PATH))
	var keys: Array = written[0].keys()
	keys.sort()
	_check(SavedHosts.new().list()[0].get("id") == ID and not SavedHosts.new().list()[1].has("id")
		and keys == ["id", "last_used_unix", "name", "origin"] and written[0].origin == FIRST
		and written[0].name == "First" and written[1].size() == 3,
		"an identifier is one more field beside the three: %s" % [written])

	hosts.remember(SECOND, "Second")
	hosts.remember(FIRST, "Renamed")
	_check(hosts.list()[0].get("id") == ID and not hosts.list()[1].has("id"),
		"a connection that heard none keeps the identifier: %s" % [hosts.list()])
	hosts.remember(FIRST, "Renamed", "not an identifier")
	_check(hosts.list()[0].get("id") == ID, "nor does one of another form replace it")
	hosts.remember(FIRST, "Renamed", OTHER)
	_check(SavedHosts.new().list()[0].get("id") == OTHER, "another game at the address replaces it")

	_write('[{"origin":"%s","name":"First","last_used_unix":200,"id":"short"},' % FIRST \
		+ '{"origin":"%s","name":"Second","last_used_unix":100,"id":7,"more":true}]' % SECOND)
	var loaded := SavedHosts.new().list()
	_check(loaded.size() == 2 and not loaded[0].has("id") and not loaded[1].has("id"),
		"an unusable identifier or an unknown field costs no host: %s" % [loaded])


func _write(text: String) -> void:
	var file := FileAccess.open(HOSTS_PATH, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _check_control_names(hosts: SavedHosts) -> void:
	hosts.remember("https://keep-me:13337", "Good")
	var controls: Array[int] = [1, 11, 31, 10, 9]
	var names: Dictionary[String, String] = {}
	for control: int in controls:
		var origin: String = "https://lan-host:%d" % (13338 + control)
		var host_name: String = "A" + String.chr(control) + r"\vB"
		hosts.remember(origin, host_name)
		names[origin] = host_name
	var reloaded: Array[Dictionary] = SavedHosts.new().list()
	var matching_names: int = 0
	for entry: Dictionary in reloaded:
		if names.has(entry.origin) and names[entry.origin] == entry.name:
			matching_names += 1
	var serialized: String = FileAccess.get_file_as_string(HOSTS_PATH).trim_suffix("\n")
	var forbidden: RegEx = RegEx.create_from_string(r"\\\\(*SKIP)(*F)|\\v|[\x00-\x1f]")
	_check(reloaded == hosts.list() and reloaded.size() == 8 and matching_names == controls.size()
		and forbidden.search(serialized) == null,
		"round-trip control characters and a literal backslash-v in saved names")


func _check_limited_write() -> void:
	var hosts: SavedHosts = SavedHosts.new()
	hosts.remember("https://keep-me:13337", "Good")
	var before: PackedByteArray = FileAccess.get_file_as_bytes(HOSTS_PATH)
	var entries: Array[Dictionary] = hosts.list()
	hosts.remember("https://lan-host:13338", "Second")
	var after: PackedByteArray = FileAccess.get_file_as_bytes(HOSTS_PATH)
	_check(before.size() > 0 and before.size() < 100 and entries.size() == 1 and before == after
		and hosts.list() == entries and SavedHosts.new().list() == entries
		and not FileAccess.file_exists(HOSTS_PATH + ".tmp"),
		"preserve the original list under a 100-byte file size limit")


func _finish() -> void:
	print("Saved hosts cases: %d passed, %d failed, 0 skipped" % [_passed, _failures])
	quit(0 if _failures == 0 else 1)


func _write_corrupt_file() -> bool:
	var file: FileAccess = FileAccess.open(HOSTS_PATH, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string("{truncated")
	file.close()
	return true


func _check(ok: bool, label: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + label)
	if ok:
		_passed += 1
	else:
		_failures += 1
