extends SceneTree
## Exercise the real background interpreter from a scene with no inputs,
## metrics, network or stream. A frame tick never waits for a reply.

const Predictor = preload("res://shell/session/predictor.gd")
const VECTORS := "res://docs/vectors/session/"
var predictor := Predictor.new()
var modules: Dictionary
var fixture: Dictionary
var checks := 0
var failed := false


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		printerr("FAIL ", label)
		failed = true


func start(name: String) -> void:
	var hex: String = modules[name][0].input.module
	check(predictor.startup(hex.hex_decode()), name + " started asynchronously")
	check(not predictor.ready and not predictor.busy, "starting")
	var expires := Time.get_ticks_msec() + 2000
	while not predictor.ready and not predictor.failed and Time.get_ticks_msec() < expires:
		await process_frame
		predictor.poll()


func result(current: Variant) -> Dictionary:
	var expires := Time.get_ticks_msec() + 1500
	while predictor.busy and Time.get_ticks_msec() < expires:
		await process_frame
		var reply := predictor.poll(current)
		if not reply.is_empty():
			return reply
	return {}


func run() -> void:
	modules = JSON.parse_string(FileAccess.get_file_as_string(VECTORS + "guest-module.json"))
	var batches: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(VECTORS + "guest-batch.json"))
	fixture = batches.conformance[0].input
	await start("conformance")
	check(predictor.ready, "prepared")
	var copy: Array = fixture.bindings.duplicate(true)
	var first := {"input": fixture.input, "bindings": copy}
	check(predictor.submit([first]), "submit")
	copy[0].generation += 1
	check(predictor.busy and not predictor.ready and not predictor.submit([first]),
		"no second call while waiting")
	var reply := await result(fixture.current)
	check(reply == batches.conformance[0].expected, "exact batch from immutable snapshot")
	check(predictor.ready, "idle after reply")
	for missing: Variant in [null, {}]:
		check(predictor.submit([fixture]), "start before invalidation")
		reply = await result(missing)
		check(reply == {"error": "stale_picture"} and predictor.ready and not predictor.failed,
			"missing picture drains the pending reply")
		check(predictor.submit([fixture]), "resubmit after invalidation")
		reply = await result(fixture.current)
		check(reply == batches.conformance[0].expected, "fresh snapshot after invalidation")
	for key: String in ["sequence", "frame", "layout", "viewGeneration", "call", "bindings"]:
		var changed: Dictionary = fixture.current.duplicate(true)
		if key == "bindings":
			changed.bindings[0].ops = 0
		else:
			changed[key] += 1
		check(predictor.submit([fixture]), "submit before " + key)
		reply = await result(changed)
		check(reply.get("error") == "stale_picture" and predictor.ready, "ignore stale " + key)
	var earlier := String(fixture.input).hex_decode()
	earlier.encode_u32(12, 3)
	var replay := {"input": earlier.hex_encode(), "bindings": fixture.bindings}
	check(predictor.submit([replay, fixture]), "one ordered job")
	reply = await result(fixture.current)
	check(reply == batches.conformance[0].expected and predictor.ready, "only live snapshot returned")
	check(not predictor.submit([fixture, {"input": "00", "bindings": []}]) and predictor.failed
		and predictor.failure_reason == "invalid_input", "invalid second input rejects the entire job")
	for name: String in ["import", "memory64", "fixed memory growth instruction"]:
		await start(name)
		check(predictor.failed and not predictor.ready, name + " rejected before execution")
	# Same valid step body, except the result truncates the last header word.
	var normal: String = modules.conformance[0].input.module
	modules.short = [{"input": {"module": normal.replace("41200b", "411f0b")}}]
	# Guard a fault by call number (i32.load offset=12). Exercise both
	# positions with a valid conformance step for the other input.
	var faults := {"trap": "00", "fuel": "03400c000b", "length": "417f0f"}
	for name: String in faults:
		for call_id in [3, 4]:
			var guard := "410028020c41%02x460440%s0b" % [call_id, faults[name]]
			var size := guard.length() >> 1
			var module := normal.replace("0a1e021900", "0a%02x02%02x00%s" % [30 + size, 25 + size, guard])
			modules[name] = [{"input": {"module": module}}]
			await start(name)
			check(predictor.ready and predictor.submit([replay, fixture]), name + " dispatched")
			reply = await result(fixture.current)
			check(reply.get("error") == "predictor_failed" and predictor.failed and not predictor.busy,
				"%s at call %d rejects whole job" % [name, call_id])
	await start("short")
	check(predictor.submit([replay, fixture]), "short replay dispatched")
	reply = await result(null)
	check(reply.get("error") == "invalid_batch" and predictor.failed, "invalid replay precedes stale check")
	await start("conformance")
	check(predictor.submit([fixture]), "restart")
	predictor.stop()
	await process_frame
	check(not predictor.busy and not predictor.ready and predictor.poll(fixture.current).is_empty(),
		"no reply after cancellation")
	await start("conformance")
	check(predictor.ready and predictor.submit([fixture]), "fresh guest")
	reply = await result(fixture.current)
	check(reply == batches.conformance[0].expected, "fresh guest has no stale work")
	predictor.stop()
	if not failed:
		print("PREDICTOR_OK ", checks)
	quit(int(failed))
