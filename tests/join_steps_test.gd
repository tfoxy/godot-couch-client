extends SceneTree
## Replays the shared cases of the list of join steps with a clock of its own.

const Steps = preload("res://shell/ui/join_steps.gd")

var _passed := 0
var _failed := 0
var _at := 0


func _init() -> void:
	var cases: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://join-steps.json"))
	for case_name: String in cases:
		_replay(case_name, cases[case_name])
	_one_reading()
	print("Join steps: %d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed else 0)


## A clock that moves at every reading: the times and the long wait come from one.
func _one_reading() -> void:
	_at = 9998
	var steps: Steps = Steps.joining(func() -> int:
		_at += 1
		return _at)
	_at += 9998
	var seconds: int = steps.list()[0].seconds
	if seconds == 9 and not steps.is_slow():
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL one reading of the clock: %d s, slow %s" % [seconds, steps.is_slow()])


# The client's clock need not start at zero.
func _clock() -> int:
	return 5000 + _at


func _replay(case_name: String, case: Dictionary) -> void:
	_at = 0
	var steps: Steps = Steps.connecting(case.players, _clock) if case.list == "connect" else Steps.joining(_clock)
	var errors := PackedStringArray()
	var checks := 0
	for action: Dictionary in case.steps:
		_at = int(action.at)
		if action.has("offered"):
			steps.offered()
		if action.has("stream"):
			steps.stream()
		if action.has("permission"):
			steps.permission(action.permission)
		if action.has("progress"):
			var record: Array = action.progress
			steps.progress(record[0], record[1] if record.size() > 1 else "")
		if not action.has("rows"):
			continue
		checks += 1
		var expected: Array[Dictionary] = []
		for row: Array in action.rows:
			expected.append({"id": row[0], "state": row[1],
					"seconds": -1 if row.size() < 3 or row[2] == null else int(row[2]),
					"label": row[3] if row.size() > 3 else ""})
		if steps.list() != expected:
			errors.append("rows at %d: %s, expected %s" % [_at, steps.list(), expected])
		# `slow` is remembered once seen, so only a case that asks for it may look.
		if action.has("shown") and steps.is_shown() != action.shown:
			errors.append("shown at %d" % _at)
		if action.has("slow") and steps.is_slow() != action.slow:
			errors.append("slow at %d" % _at)
		if action.has("next") and steps.next_ms() != int(action.next):
			errors.append("next at %d: %d" % [_at, steps.next_ms()])
	if errors.is_empty() and checks > 0:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL %s: %s" % [case_name, "; ".join(errors)])
