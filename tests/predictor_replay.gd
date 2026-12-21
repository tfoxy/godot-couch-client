extends SceneTree
## Replay an external sequence through the installed interpreter. The
## producer supplies expected raw bytes independently of native execution.

const Predictor = preload("res://shell/session/predictor.gd")


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var args := OS.get_cmdline_user_args()
	var bytes := FileAccess.get_file_as_bytes(args[0])
	var rows: Array = JSON.parse_string(FileAccess.get_file_as_string(args[1]))
	var runner := Predictor.new()
	var core := ClassDB.instantiate(&"CouchCore") as RefCounted
	var started := 0
	var count := 0
	var calls := 0
	var startup := 0
	var peak := 0
	for row: Dictionary in rows:
		if row["call"] == 1:
			calls = 0
			started = Time.get_ticks_usec()
			if not runner.startup(bytes):
				break
			while not runner.ready and not runner.failed:
				await process_frame
				runner.poll()
			startup = maxi(startup, Time.get_ticks_usec() - started)
		calls += 1
		if row["call"] != calls or not runner.submit(row.input, row.bindings):
			break
		var reply := {}
		while runner.busy:
			await process_frame
			reply = runner.poll(row.current)
		var expected: Dictionary = core.call(&"call", "guest_batch", JSON.stringify({
			"input": row.input, "bindings": row.bindings, "output": row.output,
			"current": row.current}, "", true, true))
		if not expected.get("ok", false) or reply != expected:
			printerr("Prediction mismatch at ", count, " ", row.name, " ", row["call"], " ", reply)
			break
		peak = maxi(peak, OS.get_static_memory_peak_usage())
		count += 1
	runner.stop()
	if count == 0 or count != rows.size():
		printerr("Prediction checks failed at ", count)
		quit(1)
		return
	print("NATIVE_REPLAY ", count, " bytes=", bytes.size(), " max_start_us=", startup, " engine_peak_bytes=", peak)
	quit()
