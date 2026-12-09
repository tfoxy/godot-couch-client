extends "res://shell/render_stream/receiver.gd"
## Embed the native receiver in the shell's session lifecycle.

signal first_frame
signal finished(code: int)

var _first_submitted: bool = false
var _receiver_args: Dictionary[String, String]


func _init(receiver_args: Dictionary[String, String]) -> void:
	_receiver_args = receiver_args


# RsConfig is process-wide. Scope defaults to calls into this view so they cannot
# leak into another view or become developer overrides for the next pack.
func _ready() -> void:
	var previous_args: Dictionary[String, String] = RsConfig._args
	RsConfig._args = _receiver_args
	# The receiver's source preparation completes synchronously on native builds.
	await super._ready()
	RsConfig._args = previous_args


func _process(delta: float) -> void:
	var previous_args: Dictionary[String, String] = RsConfig._args
	RsConfig._args = _receiver_args
	super._process(delta)
	RsConfig._args = previous_args


func _process_live() -> void:
	# Ordinary polling already runs inside _process. Late polling runs at frame_pre_draw.
	if not _late_poll:
		super._process_live()
		return
	var previous_args: Dictionary[String, String] = RsConfig._args
	RsConfig._args = _receiver_args
	super._process_live()
	RsConfig._args = previous_args


func debug_state_json() -> String:
	return "" if _applier == null else _applier.state_json()


func _debug_replay_record_count() -> int:
	# The bundled demo verifies the native adapter and replay framing together.
	var core: Object = _applier.get("_core") if _applier != null else null
	return _records.size() if core != null and core.is_class("RsCore") else -1


func _send(message: Dictionary) -> void:
	super._send(message)
	if not _first_submitted and message.get("type") == "ack" and message.get("stage") == "submitted":
		_first_submitted = true
		first_frame.emit()


func _log(text: String) -> void:
	if _token != "":
		text = text.replace(_token, "[redacted]")
	super._log(text)


func _quit(code: int) -> void:
	_finished = true
	set_process(false)
	if _received_file != null:
		_received_file.close()
		_received_file = null
	if _client != null:
		_client.close(1000, "receiver exit")
	# Keep the final frame and state available until the view leaves the tree.
	finished.emit(code)
