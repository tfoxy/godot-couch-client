extends SceneTree
## The device check runs to its end against a fake camera, and only debug builds start it.

const Check = preload("res://shell/scan/camera_check.gd")
const Boot = preload("res://shell/scan/camera_check_boot.gd")
const Scene = preload("res://shell/scan/camera_check.tscn")
const CameraTest = preload("res://scan_camera_test.gd")

var passed := 0
var failed := 0


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


## Runs the check against a fake camera that delivers a frame every process frame.
func results(granted: bool) -> Array[Dictionary]:
	var device := CameraTest.FakeDevice.new()
	device.granted = granted
	device.list = CameraTest.FORMATS.duplicate(true)
	var scene := Scene.instantiate() as Check
	scene.camera.device = device
	scene.sample_count = 4
	scene.sample_seconds = 0.02
	scene.cycle_count = 3
	var deliver := func() -> void: device.deliver()
	process_frame.connect(deliver)
	root.add_child(scene)
	if not granted:
		device.permission_result.emit.call_deferred(false)
	var deadline := Time.get_ticks_msec() + 20000
	while (scene.results.is_empty() or scene.results.back().result != "done") \
			and Time.get_ticks_msec() < deadline:
		await process_frame
	process_frame.disconnect(deliver)
	var found := scene.results
	check(not device.active, "camera closed at the end")
	scene.free()
	return found


func run() -> void:
	check(Boot.wanted(["--camera-check"], true), "debug build with the argument")
	check(not Boot.wanted(["--camera-check"], false), "not a release build")
	check(not Boot.wanted([], true), "not without the argument")
	check(Check.percentile([1.0, 2.0, 3.0, 4.0], 0.5) == 2.0, "median")
	check(Check.percentile([1.0, 2.0, 3.0, 4.0], 0.95) == 4.0, "p95")
	var orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	Scene.instantiate().free()
	check(int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) == orphans,
			"a check that never ran leaves no node")

	var found := await results(true)
	var names := found.map(func(line: Dictionary) -> String: return line.result)
	var offered: Array = []
	offered.resize(CameraTest.FORMATS.size())
	offered.fill("offered")
	check(names == offered + ["format", "transform", "sampling", "png", "cycles", "done"],
			"results: %s" % str(names))
	if names.size() == offered.size() + 6:
		check(found[4].width == 1280 and found[4].height == 720, "every offered size")
		found = found.slice(offered.size())
		check(found[0].width == 1024 and found[0].height == 768, "chosen format")
		check(found[1].transform == [1.0, 0.0, 0.0, 1.0], "transform")
		check(found[2].samples == 4 and found[2].empty == 0, "every sample")
		check(found[3].saved and Image.load_from_file(found[3].path).get_size() == Vector2i(1024, 768),
				"saved luma picture")
		check(found[4].opened == 3 and found[4].live == 3, "every cycle")
		# No line is long enough for the log to cut it.
		for line: Dictionary in found:
			check(line.result == "png" or JSON.stringify(line).length() < 400, "short line: " + line.result)

	found = await results(false)
	names = found.map(func(line: Dictionary) -> String: return line.result)
	check(names == ["error", "done"], "refused: %s" % str(names))

	print("Scan check: %d passed, %d failed" % [passed, failed])
	quit(0 if failed == 0 else 1)
