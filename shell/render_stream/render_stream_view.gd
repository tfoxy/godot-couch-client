extends "res://shell/render_stream/receiver.gd"
## Embed the native receiver in the shell's session lifecycle.

signal first_frame
signal stream_submitted(stream_id: String)
signal finished(code: int)

var _first_submitted := false
var _submitted_stream: String
var _receiver_args: Dictionary[String, String]
var _report_frame: Callable
var _metrics_stream: String
var _metrics_frame: int


func _init(receiver_args: Dictionary[String, String]) -> void:
	_receiver_args = receiver_args


func _start_frame_metrics(report: Callable) -> void:
	_report_frame = report
	_metrics_stream = _stream_id
	_metrics_frame = _last_applied_frame
	RenderingServer.frame_post_draw.connect(_on_metrics_draw)


func _stop_frame_metrics() -> void:
	RenderingServer.frame_post_draw.disconnect(_on_metrics_draw)
	_report_frame = Callable()
	_metrics_stream = ""
	_metrics_frame = -1


func _on_metrics_draw() -> void:
	# An earlier listener can stop metrics during this same signal emission.
	if not _report_frame.is_valid():
		return
	# Multiple transactions can share a draw, and the same picture can be drawn
	# repeatedly. Frame numbers increase within a stream and can restart on reconnect.
	if _stream_id.is_empty() or _last_applied_frame < 0:
		return
	if _metrics_frame == _last_applied_frame and _metrics_stream == _stream_id:
		return
	_metrics_stream = _stream_id
	_metrics_frame = _last_applied_frame
	_report_frame.call()


# RsConfig is process-wide. Scope defaults to calls into this view so they cannot
# leak into another view or become developer overrides for the next session.
func _ready() -> void:
	var previous_args: Dictionary[String, String] = RsConfig._args
	RsConfig._args = _receiver_args
	# The receiver's source preparation completes synchronously on native builds.
	await super._ready()
	RsConfig._args = previous_args


func _exit_tree() -> void:
	# Stop echo while the applier can still send the control to the host.
	set_input_echo(0)
	super._exit_tree()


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


func _send(message: Dictionary) -> Error:
	var sent := super._send(message)
	if message.get("type") == "ack" and message.get("stage") == "submitted":
		var stream_id: String = message["stream_id"]
		if not _first_submitted or stream_id != _submitted_stream:
			_submitted_stream = stream_id
			if not _first_submitted:
				_first_submitted = true
				first_frame.emit()
			stream_submitted.emit(stream_id)
	return sent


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
