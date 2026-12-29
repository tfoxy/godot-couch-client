extends Node
## One typed profile handle per view. All gesture decisions and expiry rules
## live in the shared core. The shell supplies receiver evidence and a clock.

signal input_requested(action: Dictionary, token: int)
signal choices_changed
signal updated
signal unavailable
signal prediction_unavailable

const Predictor = preload("res://shell/session/predictor.gd")

const JsonDocument = preload("res://shell/net/json_document.gd")
const Kinds = preload("setting_kinds.gd")
const Held = preload("held_settings.gd")
const Choices = preload("res://shell/storage/player_choices.gd")

var definitions := {}
var state := {}
var choices := {}
var active_ids := []
var pending_ids := []
# The objects of the last record: their roots in each picture let the core take a late one.
var _record_ids: Array = []
var capture := {}
var rows := []
var prediction_reason := ""
## Whether a finger plays here, which makes a tablet a phone.
var device := "phone" if OS.has_feature("mobile") else "computer"
## The negotiated session minor, or 0 for a host without one.
var minor := 0
## The game whose choices this device keeps. A host without a minor has none.
var _game := ""
var _held := Held.new()
var _unavailable: Array = []
var _generation: int
var _core: RefCounted
var _start_ms: int
var _choices_until := -1
var _deadline := Timer.new()
var _view: Node
var _allowed := false
var _closed := false
var _owned := {}
var _predictor: Predictor
var _evidence_ids := []
var _restore_accumulation := false


func _init() -> void:
	_deadline.one_shot = true
	_deadline.ignore_time_scale = true
	_deadline.timeout.connect(_timeout)
	add_child(_deadline)


## `session_minor` is the negotiated one, or 0. With one, the stored choices for
## `game` are the player's wishes.
func start(generation: int, bytes: PackedByteArray, drag_continuity := false, session_minor := 0,
		game := "") -> bool:
	var raw := bytes.get_string_from_ascii()
	if bytes.is_empty() or bytes.size() > 65536 or raw.length() != bytes.size() \
			or bytes.slice(0, 3) == PackedByteArray([239, 187, 191]) or JsonDocument._utf8.search(raw) == null:
		return false
	_core = ClassDB.instantiate(&"CouchCore") as RefCounted
	_generation = generation
	_start_ms = Time.get_ticks_msec()
	minor = session_minor
	_game = game if minor > 0 else ""
	var args := {"viewGeneration": generation, "platform": "native", "device": device,
		"text": bytes.get_string_from_utf8(), "dragContinuity": drag_continuity,
		"saved": null if _game.is_empty() else Choices.load_game(_game)}
	# The core refuses a minor that is present and not positive.
	if minor > 0:
		args["minor"] = minor
	# Stored numbers and text reach the core as they are, whatever they hold.
	var reply: Dictionary = _core.call(&"call_value", "profile_start", JsonDocument.encode(args))
	if not reply.get("ok", false):
		return false
	definitions = reply.profile
	state = reply.state
	return true


func enable_prediction(bytes: PackedByteArray) -> bool:
	if _closed or _core == null or _view != null or _predictor != null:
		return false
	var runner := Predictor.new()
	if not runner.startup(bytes):
		prediction_reason = runner.failure_reason
		return false
	_predictor = runner
	return true


func attach(view: Node, presentation: Array = []) -> bool:
	if not view.has_method("enable_movement") or not view.has_method("movement_poses"):
		return false
	_view = view
	_view.call("enable_movement")
	_view.connect("movement_applied", _applied)
	_view.connect("movement_invalidated", cancel.bind("invalidated"))
	if _predictor != null:
		if not view.has_method("movement_bounds"):
			_prediction_failed("bounds_unavailable")
		else:
			_prediction_event({"type": "prediction_start", "presentation": presentation})
			_update_accumulation()
			if _predictor != null:
				_view.tree_exiting.connect(_prediction_detached, CONNECT_ONE_SHOT)
	return true


func _update_accumulation() -> void:
	# A crossing can fall between two drag positions in the same render frame.
	if _predictor != null and is_instance_valid(_view) and _allowed:
		if Input.use_accumulated_input:
			_restore_accumulation = true
			Input.use_accumulated_input = false
	elif _restore_accumulation:
		Input.use_accumulated_input = true
		_restore_accumulation = false


func stop_prediction(restore := true) -> void:
	if _predictor == null:
		return
	if RenderingServer.frame_pre_draw.is_connected(_prediction_before_draw):
		RenderingServer.frame_pre_draw.disconnect(_prediction_before_draw)
	_predictor.stop()
	_predictor = null
	_evidence_ids = []
	_update_accumulation()
	if is_instance_valid(_view):
		if _view.tree_exiting.is_connected(_prediction_detached):
			_view.tree_exiting.disconnect(_prediction_detached)
		if restore and not _closed:
			_gesture({"type": "prediction_stop"})


func _prediction_detached() -> void:
	stop_prediction(false)


func _prediction_failed(reason := "predictor_failed") -> void:
	if _predictor == null:
		return
	prediction_reason = reason
	# Restore the normal pose table before notifying control. The profile
	# still owns its capture, including the release for a hold in progress.
	stop_prediction()
	if not _closed:
		prediction_unavailable.emit()


func _prediction_event(data: Dictionary) -> Dictionary:
	var reply := _timed("gesture_event", {"event": data})
	if not reply.get("ok", false):
		_prediction_failed()
		return {}
	_apply(reply)
	return reply


func prediction_tick() -> void:
	_drain_prediction()
	if _predictor != null and _predictor.ready and _allowed and is_instance_valid(_view):
		# Control is processed before the receiver. Defer the snapshot until all
		# nodes have processed and the receiver has applied its latest picture.
		_submit_prediction.call_deferred()


func _prediction_before_draw() -> void:
	if _predictor != null and _predictor.busy:
		_drain_prediction()


func _prediction_current() -> Variant:
	if not _allowed or not is_instance_valid(_view) or not _view.is_inside_tree():
		return null
	sync_picture()
	return _prediction_event({"type": "prediction_current"}).get("current") \
		if _predictor != null and _allowed else null


func _drain_prediction() -> void:
	if _predictor == null or _predictor.ready:
		return
	var batch := _predictor.poll(_prediction_current)
	if _predictor == null:
		return
	if _predictor.failed:
		_prediction_failed(_predictor.failure_reason)
		return
	if batch.get("ok", false):
		_prediction_event({"type": "prediction_apply", "batch": batch})


func _submit_prediction() -> void:
	# Taking a snapshot transfers its ordered evidence. Never take while a
	# call is running, even when another picture arrives in the same tick.
	if _predictor == null or not _predictor.ready or not _allowed \
			or not is_instance_valid(_view) or not _view.is_inside_tree():
		return
	sync_picture()
	if _predictor == null or not _allowed:
		return
	var bounds: Array = [] if _evidence_ids.is_empty() else _view.call("movement_bounds", _evidence_ids)
	var next := _prediction_event({"type": "prediction_take", "bounds": bounds})
	if _predictor != null and next.has("snapshot"):
		if not _predictor.submit(next.get("replay", []) + [next.snapshot]):
			_prediction_failed(_predictor.failure_reason)
		elif not RenderingServer.frame_pre_draw.is_connected(_prediction_before_draw):
			# The view has already completed setup, including any diagnostic
			# late-poll callback it registered for this signal.
			RenderingServer.frame_pre_draw.connect(_prediction_before_draw)


func _exit_tree() -> void:
	shutdown()


func shutdown() -> void:
	_closed = true
	stop_prediction()
	_deadline.stop()
	_owned.clear()
	if is_instance_valid(_view):
		_view.call("movement_clear")
	_view = null
	_core = null


func _now() -> int:
	return Time.get_ticks_msec() - _start_ms


func _invoke(method: String, args: Dictionary) -> Dictionary:
	if _closed:
		return {}
	return _core.call(&"call_value", method, JSON.stringify(args, "", false, true))


func _timed(method: String, args: Dictionary) -> Dictionary:
	args.viewGeneration = _generation
	args.nowMs = _now()
	return _invoke(method, args)


func access(allowed: bool) -> void:
	_allowed = allowed
	_update_accumulation()
	if not allowed:
		_held.lost()
		cancel("accessLost")
		choices = {}
		_choices_until = -1
		choices_changed.emit()


# Control records pass through byte-for-byte to the original session decoder.
func route(text: String) -> bool:
	var reply := _timed("profile_route", {"text": text})
	match reply.get("route", "control"):
		"control": return false
		"choices":
			if _allowed:
				choices = reply.choices
				_choices_until = reply.expiresMs
				_arm(_choices_until)
				choices_changed.emit()
		"objects":
			if _allowed:
				pending_ids = reply.ids
				_record_ids = reply.ids
				sync_picture()
	if not _allowed:
		cancel("accessLost")
	return true


func selection(kind: String, id: String, revision: int) -> Dictionary:
	if not _allowed:
		return {}
	return _timed("profile_select", {"kind": kind, "id": id, "revision": revision}).get("selection", {})


## The values a change or a preset names.
func patch_of(method: String, args: Dictionary) -> Dictionary:
	if method == "change":
		return args.patch
	for preset: Dictionary in definitions.get("presets", []):
		if method == "apply_preset" and preset.id == args.id:
			return preset.values
	return {}


## Whether a change or preset names settings of this device only. Only those are
## allowed without control of the host. A preset counts only what it does now,
## which can be nothing.
func device_only(method: String, args: Dictionary) -> bool:
	var patch := patch_of(method, args)
	var items := Kinds.named({"values": patch}, definitions.get("settings", []))
	if method == "apply_preset" and not items.is_empty():
		items = Kinds.named({"values": available(patch)}, definitions.settings)
		if items.is_empty():
			return true
	return Kinds.widest(items) == Kinds.DEVICE


func change(method: String, args: Dictionary, confirmed: bool) -> Dictionary:
	if not _allowed and not device_only(method, args):
		return {}
	var reply := _change(method, args, confirmed)
	if reply.get("ok", false):
		# Also a value that was already so is the player's choice.
		_chosen(patch_of(method, args))
	return reply


func _change(method: String, args: Dictionary, confirmed: bool) -> Dictionary:
	var reply := _invoke(method, args.merged({"confirm_host": confirmed}, true))
	if reply.get("ok", false):
		state = _invoke("settings_state", {})
	return reply


## The values of a patch or preset that do something in this game now.
func available(values: Dictionary) -> Dictionary:
	var result := {}
	for key: String in values:
		if key not in _unavailable:
			result[key] = values[key]
	return result


## The values the player has just set.
func _chosen(patch: Dictionary) -> void:
	var values := available(patch)
	_held.change(values)
	_remember(values)


## The player's choices among these values, for the next join.
func _remember(values: Dictionary) -> void:
	if _game.is_empty():
		return
	var own := {}
	for item: Dictionary in Kinds.named({"values": values}, definitions.settings):
		if Kinds.players_own(item):
			own[item.key] = values[item.key]
	if not own.is_empty():
		Choices.remember(_game, own, definitions.settings.map(func(item: Dictionary) -> String: return item.key))


## The host's settings record, for a host with a minor, with its list of
## unavailable settings or null, its gestures or null, and the keys the player
## chose in the host's picture or null. The core keeps the player's own values
## until the host has them, unless the device joined a screen already in use.
## A choice in the picture is stored like a change here, and nothing is sent for it.
func host_settings(values: Dictionary, unavailable: Variant = null, gestures: Variant = null,
		chosen: Variant = null, in_use: Variant = null) -> void:
	var args := {"values": values}
	if unavailable != null:
		args.unavailable = unavailable
	if gestures != null:
		args.gestures = gestures
	if in_use != null:
		args.inUse = in_use
	var counted: Variant = _held.record(values, chosen, unavailable != null)
	if counted != null:
		args.chosen = counted
	var reply := _invoke("host_settings", args)
	if not reply.get("ok", false):
		return
	if unavailable != null:
		_unavailable = unavailable
	state = reply.state
	_held.hold(reply.send)
	if reply.has("chosen"):
		_held.drop(reply.chosen.keys())
		_remember(reply.chosen)
	# The reply draws nothing, and a still picture brings no next drawing.
	if gestures != null and _allowed:
		sync_picture()


## What the host is to receive, once the player has control of it.
func take_settings() -> Dictionary:
	return _held.take() if _allowed and not _closed else {}


## A settings event left for the host.
func sent_settings(values: Dictionary) -> void:
	# A host without a minor names no choices, so its answers do not matter.
	if minor > 0:
		_held.sent(values)


## Values received from a host without a minor. It can set only the settings that are sent to
## it, never one of this device, and nothing without control.
func acknowledge(values: Dictionary) -> void:
	if not _allowed:
		return
	var patch := Kinds.to_send(definitions.get("settings", []).filter(Kinds.supported), values)
	if not patch.is_empty():
		_change("change", {"patch": patch}, true)


func _applied(_frame: int, _sequence: int) -> void:
	if _allowed and not _closed:
		sync_picture()


func sync_picture() -> void:
	if _closed or not is_instance_valid(_view):
		return
	var picture: Dictionary = _view.call("movement_picture")
	var current := not picture.is_empty()
	var args := {
		"picture": picture if current else null,
		"priorRoots": _view.call("movement_roots", active_ids) if current and not active_ids.is_empty() else [],
		"priorPoses": _view.call("movement_poses", active_ids) if current and not active_ids.is_empty() else [],
		"nextRoots": _view.call("movement_roots", pending_ids) if current and not pending_ids.is_empty() else [],
		"recentRoots": _view.call("movement_roots", _record_ids) if current and not _record_ids.is_empty() else [],
		"recentPoses": _view.call("movement_poses", _record_ids) if current and not _record_ids.is_empty() else [],
	}
	_apply(_timed("gesture_sync", args))


func _arm(at: int) -> void:
	if not is_inside_tree() or _closed:
		return
	var seconds := maxf(0.001, (at - _now()) / 1000.0)
	if _deadline.is_stopped() or _deadline.time_left > seconds:
		_deadline.start(seconds)


func _timeout() -> void:
	if _closed:
		return
	if _choices_until >= 0 and _now() >= _choices_until:
		choices = {}
		_choices_until = -1
		choices_changed.emit()
	sync_picture()
	_gesture({"type": "tick"})


func _gesture(data: Dictionary) -> bool:
	if _predictor != null and data.type in ["down", "move", "up"]:
		data.bounds = [] if _evidence_ids.is_empty() else _view.call("movement_bounds", _evidence_ids)
	return _apply(_timed("gesture_event", {"event": data}))


func sent(token: int, request: int) -> bool:
	# The sender registers the token before the socket write. This response
	# cannot contain new effects and must not re-enter the outer batch.
	var reply := _timed("gesture_event", {"event": {"type": "sent", "token": token, "requestId": request}})
	return reply.get("ok", false)


func result(reply: Dictionary) -> void:
	_gesture({"type": "result", "requestId": reply.requestId, "outcome": reply.outcome, "hostFrame": reply.hostFrame})


func cancel(reason: String = "cancel") -> void:
	if not _closed:
		_gesture({"type": "cancel", "reason": reason})
		_owned.clear()


func _apply(reply: Dictionary) -> bool:
	if _closed:
		return false
	if not reply.get("ok", false):
		unavailable.emit()
		return true
	active_ids = reply.activeIds
	if _predictor != null:
		_evidence_ids = reply.get("evidenceIds", [])
	pending_ids = reply.pendingIds
	capture = reply.capture if reply.capture != null else {}
	if reply.nextMs != null:
		_arm(reply.nextMs)
	var failed := false
	for effect: Dictionary in reply.effects:
		if _closed:
			return true
		match effect.type:
			"replace":
				var picture: Dictionary = _view.call("movement_picture")
				if picture.get("frame") != effect.frame or picture.get("sequence") != effect.sequence \
						or not _view.call("movement_apply", effect.frame, effect.rows):
					failed = true
				else:
					rows = effect.rows
			"clear":
				if is_instance_valid(_view):
					_view.call("movement_clear")
				rows = []
			"input":
				if _allowed:
					input_requested.emit(effect.action, effect.token)
			"capture":
				_owned[effect.pointer] = true
			"releasePointer":
				_owned.erase(effect.pointer)
	if _predictor != null and (failed or reply.get("predictionFallback", false)):
		_prediction_failed(reply.get("predictionReason", "replace_failed"))
		return failed or reply.consumed
	if failed:
		_view.call("movement_clear")
		rows = []
		cancel("replaceFailed")
		return true
	updated.emit()
	return reply.consumed


func has_seat(id: String) -> bool:
	for seat: Dictionary in definitions.seats:
		if seat.id == id:
			return true
	return false


func forward(event: InputEvent, fit: Rect2, content: Rect2, presentation: Vector2, scale: float) -> bool:
	if not _allowed or _closed or not is_instance_valid(_view) or event.device == InputEvent.DEVICE_ID_EMULATION:
		return false
	var device := "touch"
	var pointer := 1
	var kind := "move"
	var canceled := false
	var point: Vector2
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		pointer = event.index + 2
		point = event.position
		if event is InputEventScreenTouch:
			# A null-position up retires this contact. The core knows whether it
			# belongs to a scroll, owns a drag or was ignored during another drag.
			canceled = event.canceled
			kind = "down" if event.pressed and not canceled else "up"
	elif event is InputEventMouse:
		device = "mouse"
		point = event.position
		if event is InputEventMouseMotion and event.button_mask != 0 and not _owned.has(pointer):
			return false
		if event is InputEventMouseButton:
			if event.button_index != MOUSE_BUTTON_LEFT:
				return false
			kind = "down" if event.pressed else "up"
	else:
		return false
	var owned := _owned.has(pointer)
	if not owned and kind != "down" and not (device == "mouse" and kind == "move"):
		return false
	sync_picture()
	if _closed:
		return owned
	var inside := not canceled and fit.has_area() and fit.has_point(point)
	var at := content.position + (point - fit.position) * content.size / fit.size if inside else Vector2.ZERO
	var held: String = capture.handle if capture.get("pointer") == pointer else ""
	var hit: Dictionary = _view.call("movement_pick", at, held) if inside and not active_ids.is_empty() else {}
	# A lift can map an on-screen point outside the host presentation.
	# A missing hit makes a held drag release at its last valid position.
	var mapped: Array = hit.get("mapped", [])
	var valid: bool = mapped.size() == 2 and mapped[0] >= 0 and mapped[0] < presentation.x \
		and mapped[1] >= 0 and mapped[1] < presentation.y
	var consumed := _gesture({"type": kind, "device": device, "pointer": pointer,
		"logical": [point.x / scale, point.y / scale], "at": [at.x, at.y] if inside else null,
		"presentation": [presentation.x, presentation.y], "hit": hit if valid else null})
	if not hit.is_empty() and not valid:
		consumed = true
	if consumed and kind == "down":
		_owned[pointer] = true
	if kind == "up":
		_owned.erase(pointer)
	return consumed or owned
