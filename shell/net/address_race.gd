extends Node
## Picks which of one game's addresses to ask, for a join link that lists several. It opens
## a plain TCP connection to all of them at once, sends nothing, and closes them all.
## See docs/session.md.

## The address to ask, once: the first one when none opened.
signal finished(origin: String)
## An address took a connection, once for each, and before `finished`.
signal opened(origin: String)

const ConnectionCheck = preload("connection_check.gd")

## In milliseconds from the player's selection: how long the link's first address has to
## open before another may win, and how long the race lasts at most.
const FIRST_MS := 300
const LIMIT_MS := 2000

var services := ConnectionCheck.Services.new()

var _origins: Array[String] = []
var _probes: Array[ConnectionCheck.Probe] = []
var _since_ms := 0
## The address that opened first, or -1 while none has.
var _earliest := -1
## The addresses that `opened` has named.
var _opened: Array[int] = []


## `origins` are HTTP origins in the link's order, and `since_ms` is when the player
## selected, on the services' clock. Call once.
func begin(origins: Array[String], since_ms: int) -> void:
	_origins = origins.duplicate()
	_since_ms = since_ms
	for origin: String in _origins:
		var authority := origin.get_slice("://", 1)
		var probe := services.new_probe()
		probe.open(authority.get_slice(":", 0), authority.get_slice(":", 1).to_int())
		_probes.append(probe)


func _process(_delta: float) -> void:
	tick()


func tick() -> void:
	if _probes.is_empty():
		return
	var elapsed := services.now_ms() - _since_ms
	var first := StreamPeerTCP.STATUS_NONE
	var waiting := false
	for index in _probes.size():
		var status := _probes[index].status()
		if index == 0:
			first = status
		if status == StreamPeerTCP.STATUS_CONNECTED:
			if _earliest < 0:
				_earliest = index
			if not _opened.has(index):
				_opened.append(index)
				opened.emit(_origins[index])
		waiting = waiting or status == StreamPeerTCP.STATUS_CONNECTING
	var winner := -1
	if first == StreamPeerTCP.STATUS_CONNECTED and (elapsed <= FIRST_MS or _earliest == 0):
		winner = 0
	elif _earliest >= 0 and (elapsed > FIRST_MS or first != StreamPeerTCP.STATUS_CONNECTING):
		winner = _earliest
	elif elapsed >= LIMIT_MS or (_earliest < 0 and not waiting):
		winner = 0
	if winner < 0:
		return
	var origin := _origins[winner]
	cancel()
	finished.emit(origin)


## Closes every connection. Nothing is emitted afterwards.
func cancel() -> void:
	for probe: ConnectionCheck.Probe in _probes:
		probe.close()
	_probes.clear()


func _exit_tree() -> void:
	cancel()
