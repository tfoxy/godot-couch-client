extends "res://shell/ui/connecting_view.gd"
## One recovery spans any number of offers and control generations. Only the
## closed generation that actually drew a frame stays above its replacements.

const Entry = preload("res://shell/session/entry.gd")
const LIMIT_MS := 30000
## A normal return after a change of the screen's shape takes less, so it shows no cover.
const SHAPE_COVER_MS := 4000
const PAUSES_MS := [500, 1000, 2000]
## A host that assigns a stream answers, so LIMIT_MS never runs out while each one is lost
## before its first picture: those are counted instead.
const EARLY_LOSSES := 5
const ACCESS_MS := 2000
static var TIMEOUT := Texts.t("session.the_host_did_not_answer_for_30")

@onready var shell: Entry = get_parent()
@onready var _notice: Label = $SafeArea/Margin/Center/Notice
var active := false
var retained: Entry.Attempt
var _losses := 0
var _show_at := 0
var _deadline := 0
var _request_at := -1
var _pause := 0
var _paused_at := -1
var _answered_at := -1
var _seat_retry: Dictionary[String, String] = {}


func _ready() -> void:
	super()
	$Background.color = get_theme_color("dim", "Couch")
	%Cancel.text = Texts.t("session.leave_short")
	%Message.text = Texts.t("session.reconnecting")
	cancelled.connect(shell._leave)
	back_requested.connect(shell._leave)


func _now() -> int:
	return shell.check_services.now_ms()


func _process(_delta: float) -> void:
	if not active or shell._suspended:
		return
	var now := _now()
	if _answered_at < 0 and now >= _deadline:
		var origin := shell._host.origin
		var seat := shell._selected_seat
		var player := shell._joining_as
		var layer := shell._preference
		shell.return_to_hosts(TIMEOUT)
		if not seat.is_empty():
			_seat_retry = {"origin": origin, "seat": seat, "player": player, "layer": layer}
		shell._hosts.offer_retry(origin, shell._host_name)
		return
	if not visible and now >= _show_at:
		show()
		_fit()
		shell._place_button()
		if not _covered:
			%Cancel.grab_focus()
	if _request_at >= 0 and now >= _request_at:
		_request_at = -1
		shell._fetch(shell._host)


## Only Try again at the same address carries the manual choice through
## connection help. Picking a host starts over, even at that address.
func connecting(origin: String) -> void:
	if origin == _seat_retry.get("origin") and (shell._hosts.retrying or shell._help.visible):
		shell._selected_seat = _seat_retry.seat
		shell._joining_as = _seat_retry.player
		shell._preference = _seat_retry.layer
	else:
		_seat_retry.clear()


func offered() -> void:
	_seat_retry.clear()
	_notice.hide()
	%Message.show()


func watch(attempt: Entry.Attempt) -> void:
	attempt.closed.connect(closed)
	attempt.seat_selected.connect(switch_seat)
	if active:
		attempt.progress.connect(answered)
		attempt.opening.connect(answered)
	else:
		attempt.progress.connect(shell._connecting.progress)
		attempt.opening.connect(shell._connecting.stream)


## Progress and the stream each have their own limit in the attempt.
func answered(text := "", _stage := "") -> void:
	if not active:
		return
	if _answered_at < 0:
		_answered_at = _now()
	if not text.is_empty():
		report(text)


func _resume_limit() -> void:
	if _answered_at >= 0:
		_deadline += _now() - _answered_at
		_answered_at = -1
		report(Texts.t("session.reconnecting"))


func finish() -> void:
	active = false
	_losses = 0
	hide()
	_resume_limit()
	_notice.hide()
	%Message.show()
	if is_instance_valid(shell._host):
		shell._host.polled.eager = false
	if retained != null:
		retained.queue_free()
		retained = null


func _begin(reason: String) -> void:
	shell._epoch += 1
	_resume_limit()
	if not active:
		active = true
		_pause = 0
		_show_at = _now() + (SHAPE_COVER_MS if reason == "presentation" else 500)
		_deadline = _now() + LIMIT_MS
		if shell._playing and shell._attempt != null and shell._attempt.image != null:
			retained = shell._attempt
		else:
			# Nothing stands behind this view that a short wait could keep undisturbed.
			_show_at = _now()
	if reason == "presentation" and retained != null:
		# The old picture stands, so the new one should not wait a frame for each step.
		shell._host.polled.eager = true
	shell._drop_attempt()
	shell._connecting.hide()
	shell._place_button()
	if shell._suspended:
		_paused_at = _now()
	elif reason in ["presentation", "seat"]:
		_request_at = _now()
	else:
		retry()


func retry() -> void:
	_request_at = _now() + PAUSES_MS[_pause]
	_pause = mini(_pause + 1, PAUSES_MS.size() - 1)


func pause() -> void:
	if active:
		_paused_at = _now()


func resume() -> void:
	if active:
		var elapsed := _now() - _paused_at
		_deadline += elapsed
		_show_at += elapsed
		_request_at = -1
	shell._fetch(shell._host)


func switch_seat(id: String) -> void:
	shell._player_id = ""
	shell._selected_seat = id
	shell._may_report = true
	_begin("seat")


func change_layer() -> void:
	shell._preference = ""
	if not _seat_retry.is_empty():
		_seat_retry.layer = ""
	if shell._attempt != null:
		if active or shell._playing:
			shell._attempt.event({"type": "disconnect"})
			return
		# No picture yet. Retire this generation without treating the
		# intentional disconnect as a failure of the confirmed join.
		shell._attempt.closed.disconnect(closed)
		shell._attempt.event({"type": "disconnect"})
		shell._drop_attempt()
	elif shell._offered_generation == 0 and (shell._check == null or shell._check.has_failed()):
		return
	shell._epoch += 1
	shell._abandon_offer()
	shell._fetch(shell._host)


func closed(reason: String, message: String) -> void:
	var attempt := shell._attempt
	# Pausing the app or changing the layer also disconnects, but loses nothing.
	var lost := reason == "disconnected" and (attempt.dropped or attempt.late or not message.is_empty())
	var give_up := lost and _losses > 0 and (attempt.late or _losses >= EARLY_LOSSES)
	if lost and (_losses > 0 or (not active and not shell._playing and attempt.dropped and message.is_empty())):
		_losses += 1
	if reason == "left":
		shell.return_to_hosts(Texts.t("session.left"))
	elif reason == "denied" or attempt.refusal_code == "picture-unsupported":
		refused(attempt.refusal_code, message)
	elif attempt.seat_failed:
		choose_again(message)
	elif not give_up and reason in ["disconnected", "presentation"] and (active or shell._playing or reason == "presentation" or attempt.dropped):
		if shell._selected_seat.is_empty() and (shell._playing or not attempt.player_id.is_empty()):
			shell._player_id = attempt.player_id
		_begin(reason)
	elif shell._suspended:
		shell._drop_attempt()
	elif not message.is_empty():
		shell.return_to_hosts(message)
	elif reason in ["disconnected", "invalid_control", "overflow"]:
		shell.return_to_hosts(Texts.t("session.ended"))
	else:
		shell.return_to_hosts(reason)


func refused(code: String, text: String) -> void:
	_resume_limit()
	var has_page := not shell._host.other_page.is_empty()
	if not shell._selected_seat.is_empty() and not (has_page and code == "picture-unsupported"):
		choose_again(Entry.Attempt.SEAT_UNAVAILABLE if code in ["name-unknown", "place-taken"] else text)
	elif code == "place-taken":
		if shell._player_id.is_empty():
			choose_again("")
			return
		# Clearing the ID limits both picks and reconnects to one retry by name.
		shell._player_id = ""
		shell._drop_attempt()
		shell._fetch(shell._host)
	elif active and code == "access-off":
		if shell._attempt != null:
			shell._drop_attempt()
		%Message.hide()
		_notice.text = ScreenLayout.display_text(text)
		_notice.show()
		_show_at = _now()
		_request_at = _now() + ACCESS_MS
		_deadline = _now() + LIMIT_MS
	elif code == "name-unknown":
		choose_again("")
	elif code.is_empty() and not has_page:
		shell.return_to_hosts(text)
	else:
		finish()
		shell._drop_attempt()
		shell._connecting.present(shell._host_name)
		shell._selection.refused(shell._hosts.settings, shell._host, code, text)
		if not shell._selection.waits_for_access():
			shell._hold_landscape(false)


## A failed manual choice must never turn into automatic assignment. A usable
## offer already in hand can still show the player list, including at layer C.
func choose_again(text: String) -> void:
	var need_offer := shell._attempt != null
	finish()
	shell._hold_landscape(false)
	shell._drop_attempt()
	shell._selected_seat = ""
	shell._joining_as = ""
	shell._player_id = ""
	shell._selection_reason = text
	# Even a silent refusal must bypass automatic join and the empty-list shortcut.
	shell._choosing = true
	shell._connecting.present(shell._host_name)
	if need_offer:
		shell._connecting.connecting_steps(true)
		shell._fetch(shell._host)
	elif not shell._offer.is_empty():
		shell._use_offer()
	else:
		shell._selection.present(shell._hosts.settings, shell._host, false, text, true)
