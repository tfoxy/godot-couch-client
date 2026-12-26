extends SceneTree

const NET_CLASS: StringName = &"CouchNet"
const DEADLINE_MSEC: int = 10000

var _passed: int
var _failed: int


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not ClassDB.class_exists(NET_CLASS):
		printerr("FAIL  CouchNet is not registered")
		quit(1)
		return
	_check_requests()
	await _check_probe()
	_check_cancel()
	print("CouchNet cases: %d passed, %d failed" % [_passed, _failed])
	if _failed == 0:
		print("NET_CHECK_OK %d" % _passed)
	quit(int(_failed != 0))


func _new_net() -> RefCounted:
	return ClassDB.instantiate(NET_CLASS) as RefCounted


func _request(host: String, port: int) -> String:
	return JSON.stringify({"host": host, "port": port, "timeoutMs": 4500})


func _check_requests() -> void:
	var net: RefCounted = _new_net()
	var refused: bool = not net.call(&"start", _request("localhost", 80)) \
		and not net.call(&"start", _request("127.0.0.01", 80)) \
		and not net.call(&"start", "{")
	_check("names and malformed requests are refused", refused and net.call(&"poll") == null)


func _check_probe() -> void:
	var server: TCPServer = TCPServer.new()
	if server.listen(0, "127.0.0.1") != OK:
		_check("local server listens", false)
		return
	var net: RefCounted = _new_net()
	var request: String = _request("127.0.0.1", server.get_local_port())
	_check("start accepts one run", net.call(&"start", request) and not net.call(&"start", request))
	var deadline: int = Time.get_ticks_msec() + DEADLINE_MSEC
	var result: Variant = null
	while result == null and Time.get_ticks_msec() < deadline:
		await process_frame
		result = net.call(&"poll")
	server.stop()
	if not result is Dictionary:
		_check("probe finishes", false)
		return
	var report: Dictionary = result
	var facts: Dictionary = report.get("facts", {})
	var tcp: Dictionary = facts.get("tcp", {})
	_check("a listening port is reachable", report.get("verdict") == "reachable"
		and report.get("certain") == true and tcp.get("result") == "ok" and tcp.get("ms") is int)
	_check("facts name the route", facts.get("host") == "127.0.0.1" and facts.get("source") == "127.0.0.1"
		and facts.get("onLink") == true and facts.get("interfaces") is Array)
	_check("the result stays", net.call(&"poll") == result)


func _check_cancel() -> void:
	var net: RefCounted = _new_net()
	net.call(&"start", _request("127.0.0.1", 9))
	net.call(&"cancel")
	_check("a cancelled run reports nothing", net.call(&"poll") == null)
	var dropped: RefCounted = _new_net()
	dropped.call(&"start", _request("127.0.0.1", 9))


func _check(name: String, passed: bool) -> void:
	if passed:
		_passed += 1
		print("PASS  " + name)
	else:
		_failed += 1
		printerr("FAIL  " + name)
