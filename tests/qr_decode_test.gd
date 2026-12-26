extends SceneTree

const QR_CLASS: StringName = &"CouchQr"
const FIXTURE: String = "res://fixtures/qr/address.txt"
const EXPECTED: String = "http://192.168.1.5:13337/"
const SCALE: int = 6
const QUIET: int = 4
const DEADLINE_MSEC: int = 10000


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not ClassDB.class_exists(QR_CLASS):
		printerr("FAIL  CouchQr is not registered")
		quit(1)
		return
	var rows: PackedStringArray = FileAccess.get_file_as_string(FIXTURE).split("\n", false)
	var side: int = (rows.size() + 2 * QUIET) * SCALE
	var luma: PackedByteArray = PackedByteArray()
	luma.resize(side * side)
	luma.fill(220)
	for y: int in side:
		for x: int in side:
			var row: int = floori(float(y) / SCALE) - QUIET
			var column: int = floori(float(x) / SCALE) - QUIET
			if row >= 0 and row < rows.size() and column >= 0 and column < rows.size() and rows[row][column] == "1":
				luma[y * side + x] = 30
	var qr: RefCounted = ClassDB.instantiate(QR_CLASS) as RefCounted
	var refused: bool = not qr.call(&"submit", luma, side, side + 1) and not qr.call(&"submit", luma, -1, side)
	var accepted: bool = qr.call(&"submit", luma, side, side)
	var deadline: int = Time.get_ticks_msec() + DEADLINE_MSEC
	var texts: PackedStringArray = PackedStringArray()
	while accepted and texts.is_empty() and Time.get_ticks_msec() < deadline:
		await process_frame
		texts = qr.call(&"take")
	var passed: bool = refused and accepted and texts == PackedStringArray([EXPECTED]) \
		and (qr.call(&"take") as PackedStringArray).is_empty()
	if passed:
		print("QR_DECODE_OK 1")
	else:
		printerr("FAIL  refused %s, accepted %s, texts %s" % [refused, accepted, texts])
	quit(int(not passed))
