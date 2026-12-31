extends RefCounted
## The rules of the list of join steps: which row runs, and how long each one has taken.
## No drawing. The web client's `web/src/join/steps.ts` follows the same rules, and both
## replay `docs/vectors/session/join-steps.json`.

## The list before the player form stays away this long.
const REVEAL_MS := 500
## After this long in one row the player is told that it can take longer.
const SLOW_MS := 10000
const STAGES: Array[String] = ["seat", "starting", "joining", "picture"]


class Row:
	var id: String
	## A text in place of the row's own.
	var label := ""
	var start := -1
	var end := -1

	func _init(row_id: String) -> void:
		id = row_id


var _rows: Array[Row] = []
var _current := 0
var _long := false
var _answered := false
var _unstaged := false
var _started: int
var _reveal: int
## Returns the client's monotonic time in milliseconds.
var _now: Callable


func _init(ids: Array[String], reveal: int, now := Callable()) -> void:
	_now = now if now.is_valid() else Time.get_ticks_msec
	_reveal = reveal
	_started = _now.call()
	for id: String in ids:
		_rows.append(Row.new(id))
	_rows[0].start = _started


## Before the player form. Without a list of players there is no second row.
static func connecting(players: bool, now := Callable()) -> RefCounted:
	var ids: Array[String] = ["reach"]
	if players:
		ids.append("players")
	return new(ids, REVEAL_MS, now)


## After Join.
static func joining(now := Callable()) -> RefCounted:
	return new(STAGES.duplicate(), 0, now)


func is_shown() -> bool:
	return int(_now.call()) - _started >= _reveal


## As of the last `list`: one reading of the clock gives the times and this, so the
## long wait is never said while the row still shows less.
func is_slow() -> bool:
	return _long


## The system asks the player for its permission while the first row runs.
func permission(text: String) -> void:
	if _rows[0].id == "reach":
		_rows[0].label = text


## The host's offer is there.
func offered() -> void:
	_rows[0].label = ""
	_advance("players")


## A `progress` record. A host whose first one names no stage has no middle rows.
func progress(text: String, stage := "") -> void:
	if not _answered:
		_answered = true
		_unstaged = stage.is_empty()
		if _unstaged:
			var running := _rows[_current].id
			_rows.assign(_rows.filter(func(row: Row) -> bool: return row.id != "starting" and row.id != "joining"))
			_current = maxi(0, _index(running))
	if _unstaged:
		_rows[0].label = text
	if not stage.is_empty():
		_advance(stage)


## The host's picture is on its way.
func stream() -> void:
	_advance("picture")


func _index(id: String) -> int:
	for index in _rows.size():
		if _rows[index].id == id:
			return index
	return -1


func _advance(id: String) -> void:
	var next := _index(id)
	if next <= _current:
		return
	var now: int = _now.call()
	var left := _rows[_current]
	left.end = now
	_long = _long or now - left.start >= SLOW_MS
	_current = next
	_rows[next].start = now


## One entry for each row: `id`, `state` (`done`, `running` or `waiting`), `seconds` (-1
## for a skipped and a waiting row) and `label`.
func list() -> Array[Dictionary]:
	var now: int = _now.call()
	_long = _long or now - _rows[_current].start >= SLOW_MS
	var result: Array[Dictionary] = []
	for index in _rows.size():
		var row := _rows[index]
		var state := "done" if index < _current else "running" if index == _current else "waiting"
		var seconds := -1
		if row.start >= 0:
			seconds = floori(((row.end if row.end >= 0 else now) - row.start) / 1000.0)
		result.append({"id": row.id, "state": state, "seconds": seconds, "label": row.label})
	return result


## How long until a time on screen changes, or until the list appears, in milliseconds.
func next_ms() -> int:
	var now: int = _now.call()
	if now - _started < _reveal:
		return _started + _reveal - now
	return 1000 - (now - _rows[_current].start) % 1000
