extends RefCounted
## The session owns its latest unsent state and ordered evidence while busy.
## Read a reply without blocking. Resolve the applied identity and grants
## only when there is output to validate.
## A terminal error discards the guest. The caller keeps ordinary input active.

var ready: bool:
	get: return _started and not busy
var busy: bool:
	get: return not _pending.is_empty()
var failed := false
var _started := false
var _runner: RefCounted
var _core: RefCounted
var _pending: Array[Dictionary] = []
var failure_reason := ""


func startup(module: PackedByteArray) -> bool:
	stop()
	failed = false
	failure_reason = ""
	if not ClassDB.class_exists(&"CouchPredictor") or not ClassDB.class_exists(&"CouchCore"):
		_fail("unavailable")
		return false
	_runner = ClassDB.instantiate(&"CouchPredictor") as RefCounted
	_core = ClassDB.instantiate(&"CouchCore") as RefCounted
	if _runner == null or _core == null or not _runner.call(&"startup", module):
		_fail("startup")
		return false
	return true


func submit(inputs: Array) -> bool:
	if not ready:
		return false
	if inputs.is_empty() or inputs.size() > 8:
		_fail("invalid_input")
		return false
	var buffers: Array[PackedByteArray] = []
	for entry: Dictionary in inputs:
		var input: String = entry.input
		var bindings: Array = entry.bindings
		if input.length() > 65536 or bindings.size() > 64:
			_fail("invalid_input")
			return false
		var request := {"input": input, "bindings": bindings.duplicate(true)}
		var checked: Dictionary = _core.call(&"call_value", "guest_snapshot", JSON.stringify(request, "", true, true))
		if not checked.get("ok", false):
			_fail("invalid_input")
			return false
		buffers.append(input.hex_decode())
		_pending.append(request)
	if not _runner.call(&"submit", buffers):
		_fail("submit_failed")
		return false
	return true


func _batch(request: Dictionary, output: PackedByteArray, current: Dictionary) -> Dictionary:
	request.output = output.hex_encode()
	request.current = current
	return _core.call(&"call_value", "guest_batch", JSON.stringify(request, "", true, true))


func poll(current: Variant = null) -> Dictionary:
	if _runner == null or ready:
		return {}
	var response: Variant = _runner.call(&"take_reply")
	if response == null:
		return {}
	if response is bool:
		if not response or _started:
			return _fail("predictor_failed")
		_started = true
		return {}
	if not busy or not response is Array or response.size() != _pending.size():
		return _fail("predictor_failed")
	# A replay is checked against its own submitted picture even if the live
	# picture is already stale. Only the final batch can leave this runner.
	for i in range(_pending.size() - 1):
		var replay := _pending[i]
		var header := String(replay.input).left(48).hex_decode()
		var identity := {"viewGeneration": header.decode_u32(4), "layout": header.decode_u32(8),
			"call": header.decode_u32(12), "sequence": header.decode_u32(16),
			"frame": header.decode_u32(20), "bindings": replay.bindings}
		if not _batch(replay, response[i], identity).get("ok", false):
			return _fail("invalid_batch")
	if current is Callable:
		current = (current as Callable).call()
		if not busy:
			return {}
	var request: Dictionary = _pending.back()
	_pending.clear()
	# Transport invalidation can leave no current picture at all. Drain
	# this reply before accepting a snapshot for the replacement picture.
	if current == null or (current is Dictionary and (current as Dictionary).is_empty()):
		return {"error": "stale_picture"}
	var batch := _batch(request, response.back(), current)
	if batch.get("ok", false) or batch.get("error") == "stale_picture":
		return batch
	return _fail("invalid_batch")


func _fail(reason: String) -> Dictionary:
	stop()
	failed = true
	failure_reason = reason
	return {"error": reason}


func stop() -> void:
	if _runner != null:
		_runner.call(&"stop")
	_runner = null
	_core = null
	_pending.clear()
	_started = false
