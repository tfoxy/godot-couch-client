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
var _pending := {}


func startup(module: PackedByteArray) -> bool:
	stop()
	failed = false
	if not ClassDB.class_exists(&"CouchPredictor") or not ClassDB.class_exists(&"CouchCore"):
		_fail("unavailable")
		return false
	_runner = ClassDB.instantiate(&"CouchPredictor") as RefCounted
	_core = ClassDB.instantiate(&"CouchCore") as RefCounted
	if _runner == null or _core == null or not _runner.call(&"startup", module):
		_fail("startup")
		return false
	return true


func submit(input: String, bindings: Array) -> bool:
	if not ready:
		return false
	if input.length() > 65536 or bindings.size() > 64:
		_fail("invalid_input")
		return false
	var request := {"input": input, "bindings": bindings.duplicate(true)}
	var checked: Dictionary = _core.call(&"call", "guest_snapshot", JSON.stringify(request, "", true, true))
	if not checked.get("ok", false) or not _runner.call(&"submit", input.hex_decode()):
		_fail("invalid_input")
		return false
	_pending = request
	return true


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
	if not busy or not response is PackedByteArray:
		return _fail("predictor_failed")
	if current is Callable:
		current = (current as Callable).call()
		if not busy:
			return {}
	var request := _pending
	_pending = {}
	# Transport invalidation can leave no current picture at all. Drain
	# this reply before accepting a snapshot for the replacement picture.
	if current == null or (current is Dictionary and (current as Dictionary).is_empty()):
		return {"error": "stale_picture"}
	request.output = response.hex_encode()
	request.current = current
	var batch: Dictionary = _core.call(&"call", "guest_batch", JSON.stringify(request, "", true, true))
	if batch.get("ok", false) or batch.get("error") == "stale_picture":
		return batch
	return _fail("invalid_batch")


func _fail(reason: String) -> Dictionary:
	stop()
	failed = true
	return {"error": reason}


func stop() -> void:
	if _runner != null:
		_runner.call(&"stop")
	_runner = null
	_core = null
	_pending = {}
	_started = false
