extends SceneTree
## Loads the host library by absolute path at run time (HOST_TEST_EXTENSION), drives CouchHost and
## unloads it again. Prints a CHECK line per point; exits non-zero on a failed point.

## Statuses of the library's C interface.
const OK_STATUS := 0
const TOO_LONG_STATUS := 2
const STARTED_STATUS := 7

var _failed := 0


func _initialize() -> void:
	var extension := OS.get_environment("HOST_TEST_EXTENSION")
	var loaded: int = GDExtensionManager.load_extension(extension)
	var usable := ClassDB.class_exists("CouchHost") and ClassDB.can_instantiate("CouchHost")
	_check("load", loaded == GDExtensionManager.LOAD_STATUS_OK and usable and _mapped(),
			"status %d, class %s" % [loaded, usable])
	if usable:
		_drive()
		_release()
	var unloaded: int = GDExtensionManager.unload_extension(extension)
	_check("unload", unloaded == GDExtensionManager.LOAD_STATUS_OK
			and not ClassDB.class_exists("CouchHost"), "status %d" % unloaded)
	quit(0 if _failed == 0 else 1)


## Start, call, poll, wait and stop, with two objects on the process's one host.
func _drive() -> void:
	var host: RefCounted = ClassDB.instantiate("CouchHost")
	var other: RefCounted = ClassDB.instantiate("CouchHost")

	var started: int = host.call("start")
	var again: int = other.call("start")
	_check("start", started == OK_STATUS and again == STARTED_STATUS,
			"%d then %d" % [started, again])

	var answer := _json(host.call("call_json", JSON.stringify({"qr": "https://example.test/"})))
	var size := int(answer.get("size", 0))
	var rows: Array = answer.get("rows", [])
	var configured: String = host.call("call_json", JSON.stringify({"configure": {
			"name": "Living room", "host": "192.168.1.5", "port": 13337,
			"executable": OS.get_executable_path(), "settings_dir": OS.get_user_data_dir(),
			"firewall": false}}))
	var refused := _json(host.call("call_json", "x".repeat(65537)))
	_check("call", size >= 21 and rows.size() == size and String(rows[0]).length() == size
			and configured == "{}" and int(refused.get("status", -1)) == TOO_LONG_STATUS,
			"size %d, configure %s, oversized %s" % [size, configured, refused])

	var nothing: String = other.call("poll")
	var before := Time.get_ticks_msec()
	var waited: int = other.call("wait", 30)
	var took := Time.get_ticks_msec() - before
	# A typed call takes the engine's other call path.
	var typed: Variant = ClassDB.instantiate("CouchHost")
	var typed_waited: int = typed.wait(0)
	typed = null
	_check("poll", nothing.is_empty() and waited == OK_STATUS and took >= 29
			and typed_waited == OK_STATUS,
			"'%s', wait %d after %d ms, typed %d" % [nothing, waited, took, typed_waited])

	# A wait on a thread ends by another object's stop, long before its time.
	var thread := Thread.new()
	before = Time.get_ticks_msec()
	thread.start(func() -> int: return host.call("wait", 60000))
	var stopped: int = other.call("stop")
	var woken: int = thread.wait_to_finish()
	took = Time.get_ticks_msec() - before
	var stopped_again: int = host.call("stop")
	_check("stop", stopped == OK_STATUS and stopped_again == OK_STATUS and woken == OK_STATUS
			and took < 30000, "%d then %d, wait %d after %d ms"
			% [stopped, stopped_again, woken, took])

	# Freeing one object leaves the other's handle and the started host.
	started = host.call("start")
	host = null
	again = other.call("start")
	var still: int = other.call("wait", 0)
	_check("holders", started == OK_STATUS and again == STARTED_STATUS and still == OK_STATUS,
			"%d then %d, wait %d" % [started, again, still])


## Freeing the last object of a started host stops it: the next one starts afresh.
func _release() -> void:
	var host: RefCounted = ClassDB.instantiate("CouchHost")
	var started: int = host.call("start")
	host = null
	var next: RefCounted = ClassDB.instantiate("CouchHost")
	var fresh: int = next.call("start")
	_check("release", started == OK_STATUS and fresh == OK_STATUS,
			"%d then %d" % [started, fresh])


func _json(text: String) -> Dictionary:
	var value: Variant = JSON.parse_string(text) if not text.is_empty() else null
	return value if value is Dictionary else {}


func _mapped() -> bool:
	var maps := FileAccess.open("/proc/self/maps", FileAccess.READ)
	while maps != null:
		var line := maps.get_line()
		if line.is_empty():
			break
		if line.contains("libcouch_host.so"):
			return true
	return false


func _check(point: String, passed: bool, detail: String) -> void:
	if passed:
		print("CHECK %s ok" % point)
	else:
		_failed += 1
		print("CHECK %s FAIL %s" % [point, detail])
