extends Node
## One control socket and one installed receiver per generation. The host (and
## therefore the core handle) survives replacement of this entire node.

const Texts = preload("res://shell/ui/texts.gd")

signal progress(text: String, stage: String)
## The receiver is about to start.
signal opening
signal submitted
## `image` was made. It stays until the attempt is freed.
signal picture_made
signal receipt_sent
signal access_changed
## What the player is told about the stream's connection has changed.
signal noted
signal settings_changed
signal seat_selected(id: String)
signal downgraded
signal prediction_disabled
signal action_result(result: Dictionary)
signal closed(reason: String, message: String)

const Host = preload("host.gd")
const Profile = preload("profile.gd")
const Controls = preload("controls.gd")
const WebTransport = preload("web_transport.gd")
const Sound = preload("sound.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")

var profile: Profile
var _had_profile := false
var _discarding := false
var _seat := ""
var player_id := ""
var refusal_code := ""
static var SEAT_UNAVAILABLE := Texts.t("join.seat_unavailable")
var seat_failed := false
var _seat_request := -1
var _requested_seat := ""
var _next_seat := ""
var host: Host
var generation: int
var view: Host.View
var revision := -1
var displayed := false
var allowed := false
var controls := Controls.new()
var values := {}
## The host's last word on whether the player's settings also change a screen
## that others look at.
var shared_screen := false
var image: TextureRect
var transport := WebTransport.new()
var sound := Sound.new()
## The stream's descriptor, with the relay's addresses.
var _descriptor := {}
## The relay's receiver has started, and the sound waits for its connection to open.
var _relay_opening := false
## The host had assigned a picture and a connection was lost. A picture that never came is not that.
var dropped := false
## The host had assigned a picture and it missed its limit.
var late := false
var _viewport: SubViewport
var _peer := WebSocketPeer.new()
var _joined := false
var _stream_identity := false
var picture_box: Callable
var now_ms: Callable = Time.get_ticks_msec
var _aspect := false
var _box := Vector2i.ZERO
var _aspect_due := -1
var _name: String
var _lang := ""
var _reason := ""
var _started: int
var _deadline: int
var _done := false
## How long a host may take to answer at all.
const ANSWER_MS := 30000
const ASPECT_QUIET_MS := 400
## From the start until the stream is described. A host may first have to start a game for
## this player. It gives up on that itself and says why, so this is longer than its usual limits.
const JOIN_MS := 120000
## From the stream's description to the first picture.
const PICTURE_MS := 30000
# Keep capacity for button and key edges when the host cannot drain motion at display rate.
const MOTION_LIMIT := 8
var _pending := 0
var _motion := {}


func _init() -> void:
	# Freed with the attempt, also one that never starts.
	add_child(sound)


func start(source: Host, offer: Dictionary, player: String, active: Profile = null, seat := "",
		requested_player := "") -> void:
	player_id = requested_player if offer.get("players", false) else ""
	_seat = seat
	profile = active
	if profile != null:
		_had_profile = true
		add_child(profile)
		profile.choices_changed.connect(settings_changed.emit)
		profile.input_requested.connect(_profile_input)
		profile.unavailable.connect(fallback)
		profile.prediction_unavailable.connect(_disable_prediction)
	host = source
	transport.note = WebTransport.remembered(host.origin)
	generation = offer.viewGeneration
	_stream_identity = offer.selected != "C" and offer.get("streamIdentity", false)
	_aspect = offer.get("aspect", false)
	_name = player
	_lang = source.lang
	sound.offered = offer.get("audio", false)
	sound.asked.connect(func(on: bool) -> void: event({"type": "audio", "on": on}))
	_started = Time.get_ticks_msec()
	_deadline = _started + ANSWER_MS
	_peer.inbound_buffer_size = 1024 * 1024
	if _peer.connect_to_url(host.control_url()) != OK:
		event({"type": "disconnect"})
	elif host.polled.eager:
		# The old picture stands, so the join should not wait a frame for each step.
		host.polled.hurry(_hurry_join)


func _join_event() -> Dictionary:
	var join := {"type": "join", "name": _name}
	if not _lang.is_empty():
		join.lang = _lang
	if not _seat.is_empty():
		join.seatId = _seat
	elif not player_id.is_empty():
		join.playerId = player_id
	if _aspect:
		_box = picture_box.call()
		_include_aspect(join)
	return join


func _join_once_open() -> void:
	if not _joined and _peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_joined = true
		event(_join_event())


## A further poll of control on its way to `join`. True once there is nothing to wait for.
func _hurry_join() -> bool:
	if not _done and not _joined and not is_queued_for_deletion():
		_peer.poll()
		_join_once_open()
		return _joined or _peer.get_ready_state() == WebSocketPeer.STATE_CLOSED
	return true


func _include_aspect(message: Dictionary) -> void:
	if _box.y > 0:
		var ratio := float(_box.x) / _box.y
		if ratio >= 0.25 and ratio <= 5.0:
			message.aspect = ratio


func picture_resized() -> void:
	if _done or not _joined or not _aspect:
		return
	var size: Vector2i = picture_box.call()
	if _box != size:
		_box = size
		_aspect_due = now_ms.call() + ASPECT_QUIET_MS


func _flush_aspect() -> void:
	if _done or _aspect_due < 0 or _descriptor.is_empty() or now_ms.call() < _aspect_due:
		return
	_aspect_due = -1
	var update := {"type": "aspect"}
	_include_aspect(update)
	if update.has("aspect"):
		# The core suppresses repeats, including the value sent in join.
		event(update)


func _process(_delta: float) -> void:
	_peer.poll()
	_join_once_open()
	while not _done and _peer.get_available_packet_count():
		var bytes := _peer.get_packet()
		var raw := bytes.get_string_from_ascii()
		if not _peer.was_string_packet() or bytes.size() > (32768 if _had_profile else 16384) or raw.length() != bytes.size() \
				or bytes.slice(0, 3) == PackedByteArray([239, 187, 191]) or JsonDocument._utf8.search(raw) == null:
			_reason = Texts.t("session.invalid_session_message")
			event({"type": "disconnect"})
			return
		var text := bytes.get_string_from_utf8()
		if profile == null or not profile.route(text):
			event({"type": "receive", "text": text})
	_flush_aspect()
	_poll_transport()
	sound.poll()
	_flush_motion()
	if profile != null:
		profile.prediction_tick()
	if _peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
		dropped = not _descriptor.is_empty()
		event({"type": "disconnect"})
	elif not displayed and Time.get_ticks_msec() > _deadline:
		late = not _descriptor.is_empty()
		if not _descriptor.is_empty() and not host.other_page.is_empty():
			refusal_code = "picture-unsupported"
			_reason = Texts.t("session.picture_timeout")
		event({"type": "disconnect"})


func event(data: Dictionary, token: int = 0) -> void:
	if _done:
		return
	# Retire the generation through the core even if the receiver heard first.
	var replaced: bool = data.type == "presentation"
	if replaced:
		data = {"type": "disconnect"}
	var request := {"viewGeneration": generation, "event": data}
	var reply: Dictionary = host.core.call(&"call_value", "session_event", JSON.stringify(request))
	if reply.has("error"):
		# A refused settings or sound event ends nothing.
		if reply.error != "stale_generation" and data.type not in ["settings", "audio"]:
			_reason = Texts.t("session.cannot_process_session_request")
			event({"type": "disconnect"})
		return
	for effect: Dictionary in reply.effects:
		match effect.type:
			"send":
				if effect.message.type == "input":
					if token != 0 and (profile == null or not profile.sent(token, effect.message.requestId)):
						event({"type": "disconnect"})
						return
					if effect.message.action.kind == "seat":
						_seat_request = effect.message.requestId
						_requested_seat = effect.message.action.id
				elif effect.message.type == "leave":
					_close_stream()
				if _send(effect.message) != OK:
					if reply.ok:
						dropped = not _descriptor.is_empty()
						event({"type": "disconnect"})
						return
				elif effect.message.type == "firstFrame":
					receipt_sent.emit()
				elif effect.message.type == "input":
					_pending += 1
				elif effect.message.type == "settings" and profile != null:
					profile.sent_settings(effect.message.values)
			"result":
				_pending -= 1
				if profile != null:
					profile.result(effect)
				action_result.emit(effect)
				if effect.requestId == _seat_request:
					_seat_request = -1
					if effect.outcome == "ok":
						_next_seat = _requested_seat
					else:
						seat_failed = true
						_reason = SEAT_UNAVAILABLE
					event({"type": "disconnect"})
					return
			"progress":
				if _descriptor.is_empty():
					_deadline = _started + JOIN_MS
				progress.emit(effect.text, effect.get("stage", ""))
			"seat":
				player_id = effect.get("playerId", "")
			"denied":
				refusal_code = effect.get("code", "")
				_reason = Host.refusal_text(refusal_code, effect.text)
			"access":
				allowed = effect.allowed
				if profile != null:
					profile.access(allowed)
				access_changed.emit()
				_send_wishes()
			"settings":
				values.merge(effect.values, true)
				shared_screen = effect.get("sharedScreen", shared_screen)
				# With a minor the core settles the record, also before there is a view.
				if profile != null and profile.minor > 0:
					profile.host_settings(effect.values, effect.get("unavailable"), effect.get("gestures"),
							effect.get("chosen"), effect.get("inUse"))
				elif profile != null:
					profile.acknowledge(effect.values)
				settings_changed.emit()
				_send_wishes()
			"discardAbove":
				if effect.layer == "B" and profile != null:
					profile.stop_prediction()
					prediction_disabled.emit()
				elif effect.layer == "C":
					_stream_identity = false
					_drop_profile()
					values.clear()
					downgraded.emit()
			"stream": _open_view(effect)
			"audio": sound.answer(effect.state)
			"release":
				# The host owns cleanup once access is revoked or control closes.
				allowed = false
				# A release can precede the close that interrupts a seat change.
				if _seat_request >= 0 and not seat_failed:
					_next_seat = _requested_seat
				_seat_request = -1
				if profile != null:
					profile.access(false)
				_pending = 0
				_motion.clear()
				controls.release_all()
			"close":
				_done = true
				_drop_profile()
				transport.cancel()
				_close_stream()
				set_process(false)
				_peer.poll()
				_peer.close()
				if not seat_failed and not _next_seat.is_empty() and effect.reason in ["disconnected", "presentation"]:
					seat_selected.emit(_next_seat)
				else:
					closed.emit("presentation" if replaced else effect.reason, _reason)


## Starts the stream's close before `leave` is sent and before control closes, since a
## host that forwards WebTransport may stop as soon as the session ends. The close is not
## waited for, so the hub may still keep the connection until it times out.
func _close_stream() -> void:
	# The last submitted texture must survive even if closing clears the receiver.
	if displayed and _viewport != null:
		_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	sound.stop()
	if is_instance_valid(view):
		view.set_process(false)
		view.live_client().close(1000, "session ended")


func _send(message: Dictionary) -> Error:
	return _peer.send_text(JSON.stringify(message))


## The player's own values that the host is still to receive.
func _send_wishes() -> void:
	var wishes := profile.take_settings() if profile != null else {}
	if not wishes.is_empty():
		event({"type": "settings", "values": wishes})


func _open_view(effect: Dictionary) -> void:
	_descriptor = host.relay(effect.descriptor)
	if _descriptor.is_empty():
		_no_relay()
		return
	_deadline = Time.get_ticks_msec() + PICTURE_MS
	revision = effect.presentationRevision
	opening.emit()
	sound.describe(effect.descriptor)
	if transport.begin(effect.descriptor, host.origin):
		_poll_transport()
	else:
		sound.use_relay()
		_start_view()


## Starts a receiver for the stream, over WebTransport when `direct`, else over the
## relay. A profile is attached only to a receiver that plays: freeing an attached one
## stops prediction, so a WebTransport receiver gets it once its connection opens.
func _start_view(direct := false) -> void:
	var descriptor := _descriptor
	var left := transport.time_left() if direct else 0
	view = host.create_view(left)
	if view != null:
		if direct:
			descriptor = transport.prepare(view.live_client(), _descriptor, left)
			# The receiver takes this up as it starts, before there is a profile on it.
			if profile != null:
				view.enable_movement()
		elif profile != null:
			_attach_profile()
			if _done:
				view.free()
				return
	if view == null or view.live_client().connect_descriptor(descriptor) != OK:
		if view != null:
			view.free()
			view = null
		if direct:
			_use_relay("failed")
		else:
			_no_relay()
		return
	view.expected_presentation = Vector2i(_descriptor.presentation[0], _descriptor.presentation[1])
	if _viewport == null:
		_add_picture()
	view.stream_submitted.connect(_submitted.bind(revision), CONNECT_DEFERRED)
	view.finished.connect(_finished, CONNECT_DEFERRED)
	_viewport.add_child(view)
	_relay_opening = not direct


func _no_relay() -> void:
	_reason = Texts.t("session.missing_relay")
	event({"type": "disconnect"})


func _attach_profile() -> void:
	if not profile.attach(view, _descriptor.presentation):
		fallback()


func _add_picture() -> void:
	_viewport = SubViewport.new()
	image = TextureRect.new()
	_viewport.disable_3d = true
	_viewport.gui_disable_input = true
	_viewport.size = view.expected_presentation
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
	image.resized.connect(cancel_input.bind("resize"))
	picture_made.emit()


## Runs before the receiver does in each frame, so a profile is on it before it
## applies its first picture.
func _poll_transport() -> void:
	if _done or not transport.waiting:
		_poll_relay()
		return
	if view == null:
		match transport.lookup():
			"found": _start_view(true)
			"none": _use_relay("failed")
	elif view.live_client().connect_outcome == "open":
		transport.opened()
		noted.emit()
		sound.use_web_transport(transport.audio_track())
		if profile != null:
			_attach_profile()


## The sound follows the picture's connection: over the relay it starts once that
## connection has opened.
func _poll_relay() -> void:
	if not _done and _relay_opening and view.live_client().connect_outcome == "open":
		_relay_opening = false
		sound.use_web_socket(_descriptor.url, _descriptor.resourceBase)


## The first connection did not open: the same stream and control connection go on
## over the relay.
func _use_relay(outcome: String) -> void:
	# A lost control connection ends the attempt, whatever the stream's did.
	if _peer.get_ready_state() != WebSocketPeer.STATE_OPEN:
		dropped = true
		event({"type": "disconnect"})
		return
	transport.missed(outcome)
	noted.emit()
	sound.use_relay()
	if view != null:
		_viewport.remove_child(view)
		view.queue_free()
		view = null
	_start_view()


func _submitted(stream_id: String, bound_revision: int) -> void:
	if _done or DisplayServer.get_name() == "headless":
		return
	var data := {"type": "submitted", "displayedRevision": bound_revision}
	if _stream_identity:
		data.streamId = stream_id
	event(data)
	if not _done and not displayed:
		displayed = true
		submitted.emit()


func _finished(_code: int) -> void:
	if _done:
		return
	var client := view.live_client()
	if view.presentation_changed or (client.close_code() == 4000 and client.close_reason() == "presentation"):
		event({"type": "presentation"})
		return
	# A connection that opened and was lost reconnects like any other.
	if transport.waiting and client.connect_outcome != "open":
		_use_relay(client.connect_outcome)
		return
	dropped = true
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
	# The displayed fit uses texture pixels, including any rounding at lower
	# resolution. Picking and wire input still use the unscaled picture pixels.
	if _viewport.size_2d_override != Vector2i.ZERO and _viewport.size_2d_override_stretch:
		size = Vector2(_viewport.size_2d_override)
	# The host applies its own window fit.
	var picture := Rect2(Vector2.ZERO, size)
	if profile != null and not controls.held.has("left"):
		var scale := minf(image.size.x / 440, image.size.y / 400) if OS.has_feature("mobile") else 1.0
		if profile.forward(input, fit, picture, size, maxf(scale, 0.001)):
			return
	var action := controls.translate(input, fit, picture)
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


func release_pad(device: int) -> void:
	for release: Dictionary in controls.release_pad(device):
		send_action(release)


func cancel_input(reason := "cancel") -> void:
	_motion.clear()
	if profile != null:
		profile.cancel(reason)
	for release: Dictionary in controls.release_all():
		send_action(release)


func _profile_input(action: Dictionary, token: int) -> void:
	if displayed and allowed and not _done:
		_motion.clear()
		event({"type": "input", "displayedRevision": revision, "action": action}, token)


func select(kind: String, id: String, selection_revision: int) -> bool:
	if profile == null or not displayed or not allowed or _done or _seat_request >= 0:
		return false
	var action := profile.selection(kind, id, selection_revision)
	if action.is_empty():
		return false
	send_action(action)
	return not _done


func _disable_prediction() -> void:
	if profile != null and not _discarding and not _done:
		event({"type": "fallback", "layer": "B"})


func fallback() -> void:
	if profile == null or _discarding or _done:
		return
	_discarding = true
	cancel_input()
	if not _seat.is_empty() or _seat_request >= 0 or not _next_seat.is_empty():
		seat_failed = true
		_next_seat = ""
		_reason = SEAT_UNAVAILABLE
		event({"type": "disconnect"})
		return
	event({"type": "fallback", "layer": "C"})


func _drop_profile() -> void:
	if profile != null:
		profile.shutdown()
		profile.queue_free()
		profile = null
	_seat_request = -1


func _exit_tree() -> void:
	sound.stop()
	transport.cancel()
	_drop_profile()
	if is_instance_valid(view):
		view.live_client().close(1000, "session ended")
	if not _done:
		_peer.close()
