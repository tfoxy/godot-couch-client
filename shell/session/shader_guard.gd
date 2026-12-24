extends RefCounted
## Keeps a host shader that hangs or crashes the app from doing so at every start.
##
## A file names the host while its shaders start and is removed once pictures have
## shown for a while, or when the view closes. Finding it at the next start means
## that the app ended in between, so one session with that host goes without them.

const PATH := "user://shaders-starting"
## How long pictures must show before the shaders count as working.
const SETTLE_SECONDS := 5.0

var _refused := ""
var _played := false
var _marked := false


func _init() -> void:
	if FileAccess.file_exists(PATH):
		_refused = FileAccess.get_file_as_string(PATH)
		DirAccess.remove_absolute(PATH)


func refuses(origin: String) -> bool:
	return not origin.is_empty() and origin == _refused


## A receiver is about to run this host's shaders.
func starting(origin: String) -> void:
	# A plain write is enough: it outlives the app, though not a power cut.
	var file := FileAccess.open(PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(origin)
		file.close()
		_marked = true


func settled() -> void:
	if _marked:
		_marked = false
		DirAccess.remove_absolute(PATH)


func played() -> void:
	_played = true


## Back at the hosts. Only a session that showed the game uses the refusal up.
func session_over() -> void:
	if _played:
		_refused = ""
	_played = false
