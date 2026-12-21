extends Node
## One control socket and one installed receiver per generation. The host (and
## therefore the core handle) survives replacement of this entire node.

signal progress(text: String)
signal submitted
signal receipt_sent
signal access_changed
signal settings_changed
signal action_result(result: Dictionary)
signal closed(reason: String, message: String)

const Host = preload("host.gd")
const Controls = preload("controls.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")

var host: Host
var generation: int
var view: Host.View
var revision := -1
var displayed := false
var allowed := false
var controls := Controls.new()
var values := {}
var image: TextureRect
var _viewport: SubViewport
var _peer := WebSocketPeer.new()
var _joined := false
var _name: String
var _reason := ""
var _deadline: int
var _done := false
# Keep capacity for button and key edges when the host cannot drain motion at display rate.
const MOTION_LIMIT := 8
var _pending := 0
var _motion := {}


func start(source: Host, offer: Dictionary, player: String) -> void:
	host = source
	generation = offer.viewGeneration
	_name = player
	_deadline = Time.get_ticks_msec() + 30000
	_peer.inbound_buffer_size = 1024 * 1024
	if _peer.connect_to_url(host.control_url()) != OK:
		event({"type": "disconnect"})


func _process(_delta: float) -> void:
	_peer.poll()
	if not _joined and _peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_joined = true
		event({"type": "join", "name": _name})
	while not _done and _peer.get_available_packet_count():
		var bytes := _peer.get_packet()
		var raw := bytes.get_string_from_ascii()
		if not _peer.was_string_packet() or bytes.size() > 16384 or raw.length() != bytes.size() \
				or bytes.slice(0, 3) == PackedByteArray([239, 187, 191]) or JsonDocument._utf8.search(raw) == null:
			_reason = "Invalid session message."
			event({"type": "disconnect"})
			return
		event({"type": "receive", "text": bytes.get_string_from_utf8()})
	_flush_motion()
	if _peer.get_ready_state() == WebSocketPeer.STATE_CLOSED or (not displayed and Time.get_ticks_msec() > _deadline):
		event({"type": "disconnect"})


func event(data: Dictionary) -> void:
	if _done:
		return
	var request := {"viewGeneration": generation, "event": data}
	var reply: Dictionary = host.core.call(&"call", "session_event", JSON.stringify(request))
	if reply.has("error"):
		if reply.error != "stale_generation":
			_reason = "Cannot process session request."
			event({"type": "disconnect"})
		return
	for effect: Dictionary in reply.effects:
		match effect.type:
			"send":
				if _peer.send_text(JSON.stringify(effect.message)) != OK:
					if reply.ok:
						event({"type": "disconnect"})
						return
				elif effect.message.type == "firstFrame":
					receipt_sent.emit()
				elif effect.message.type == "input":
					_pending += 1
			"result":
				_pending -= 1
				action_result.emit(effect)
			"progress": progress.emit(effect.text)
			"denied": _reason = effect.text
			"access":
				allowed = effect.allowed
				access_changed.emit()
			"settings":
				values.merge(effect.values, true)
				settings_changed.emit()
			"stream": _open_view(effect)
			"release":
				_pending = 0
				_motion.clear()
				controls.release_all()
			"close":
				_done = true
				if is_instance_valid(view):
					view.set_process(false)
				set_process(false)
				_peer.poll()
				_peer.close()
				closed.emit(effect.reason, _reason)


func _open_view(effect: Dictionary) -> void:
	var descriptor := host.relay(effect.descriptor)
	if not descriptor.is_empty():
		view = host.create_view()
	if view == null or view.live_client().connect_descriptor(descriptor) != OK:
		if view != null:
			view.free()
		_reason = "The host stream relay is unavailable."
		event({"type": "disconnect"})
		return
	revision = effect.presentationRevision
	_viewport = SubViewport.new()
	image = TextureRect.new()
	_viewport.disable_3d = true
	_viewport.gui_disable_input = true
	_viewport.size = Vector2i(descriptor.presentation[0], descriptor.presentation[1])
	add_child(_viewport)
	# A stream may change the default clear colour. Keep local bars independent.
	var bars := ColorRect.new()
	bars.color = Color.BLACK
	bars.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bars)
	bars.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(image)
	image.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	image.texture = _viewport.get_texture()
	image.resized.connect(cancel_input)
	view.first_frame.connect(_submitted.bind(revision), CONNECT_DEFERRED)
	view.finished.connect(_finished, CONNECT_DEFERRED)
	_viewport.add_child(view)


func _submitted(bound_revision: int) -> void:
	if _done or DisplayServer.get_name() == "headless":
		return
	event({"type": "submitted", "displayedRevision": bound_revision})
	if not _done:
		displayed = true
		submitted.emit()


func _finished(_code: int) -> void:
	event({"type": "disconnect"})


func forward(input: InputEvent) -> void:
	if not displayed or not allowed or _done:
		return
	if input is InputEventJoypadMotion:
		for edge: Dictionary in controls.axis_edges(input):
			send_action(edge)
		return
	# Match TextureRect's integer fit, including the fractional offset on odd sizes.
	var size := Vector2(_viewport.size)
	var drawn := Vector2(floorf(size.x * image.size.y / size.y), image.size.y)
	if drawn.x > image.size.x:
		drawn = Vector2(image.size.x, floorf(size.y * image.size.x / size.x))
	var fit := Rect2((image.size - drawn) / 2, drawn)
	var action := controls.translate(input, fit, view._host_content_rect)
	if not action.is_empty():
		send_action(action)


func send_action(action: Dictionary) -> void:
	if action.kind in ["move", "wheel"]:
		_motion.erase(action.kind)
		_motion[action.kind] = action
		return
	_flush_motion()
	_motion.clear()
	_send_input(action)


func _flush_motion() -> void:
	for kind: String in _motion.keys():
		if _done or _pending >= MOTION_LIMIT:
			break
		var action: Dictionary = _motion[kind]
		_motion.erase(kind)
		_send_input(action)


func _send_input(action: Dictionary) -> void:
	event({"type": "input", "displayedRevision": revision, "action": action})


func cancel_input() -> void:
	_motion.clear()
	for release: Dictionary in controls.release_all():
		send_action(release)


func _exit_tree() -> void:
	if is_instance_valid(view):
		view.live_client().close(1000, "session ended")
	if not _done:
		_peer.close()
