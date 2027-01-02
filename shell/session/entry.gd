extends Node
## The session client's launch scene.

const Texts = preload("res://shell/ui/texts.gd")

signal session_ready(host: SessionHost, offer: Dictionary)
signal settings_requested
signal fullscreen_requested
signal back_requested

const WayBack = preload("res://shell/session/way_back.gd")
const SessionHost = preload("res://shell/session/host.gd")
const HostsScreen = preload("res://shell/ui/hosts_screen.gd")
const PlayerSelection = preload("res://shell/session/player_selection.gd")
const ConnectingView = preload("res://shell/ui/connecting_view.gd")
const SavedHosts = preload("res://shell/net/saved_hosts.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")

const Profile = preload("res://shell/session/profile.gd")
const Attempt = preload("res://shell/session/attempt.gd")
const ShaderGuard = preload("res://shell/session/shader_guard.gd")
const WebTransport = preload("res://shell/session/web_transport.gd")
const Sound = preload("res://shell/session/sound.gd")
const SessionPanel = preload("res://shell/session/panel.gd")
const Layout = preload("res://shell/ui/screen_layout.gd")
const ConnectionCheck = preload("res://shell/net/connection_check.gd")
const AddressRace = preload("res://shell/net/address_race.gd")
const Announcements = preload("res://shell/net/announcements.gd")
const TroubleReport = preload("res://shell/net/trouble_report.gd")
const HostMessages = preload("res://shell/net/host_messages.gd")
const ConnectionHelp = preload("res://shell/ui/connection_help.gd")
## A fork's own code, which this project does not have. It is loaded at startup.
const EXTENSION := "res://shell/extensions/extension.gd"

## How often, in seconds, a phone looks for a cutout that changed sides.
const CUTOUT_CHECK := 0.25
static var SHADERS_REFUSED := Texts.t("join.game_effects_are_off_this_time_the")

var _attempt: Attempt
var _extension: Node
var _safe_area := Rect2()
var _host_name: String
var _anchor: String
var _previous_mode := -1
var display := Display.new()
var _unobscured_box := Vector2i.ZERO
## Landscape was asked for, the window is still upright, and no picture of this join has shown yet.
var _turning := false
var _landscape := false
var _window_obscured := false
var _typed := false
var _keep_on := false
var _suspended := false
var _focused := true
var _epoch := 0
var _edge_finger := -1
var _edge_start := Vector2.ZERO
var _host: SessionHost
var _preference := ""
## The name in use stays with a reconnect even if the player edits the next name.
var _joining_as := ""
var _player_id := ""
var _selection_reason := ""
var _choosing := false
var _before_panel: Control
var _selected_seat := ""
var _offer := {}
var _downloads: Array[Download] = []
var _offered_generation := 0
var _profile: Profile
var _guard := ShaderGuard.new()
var _settling: Timer
var _playing: bool = false
var _consumed: Dictionary = {}
## Held stick buttons by device and button. True if Settings took the press.
var _sticks: Dictionary[Vector2i, bool] = {}
## What the connection check takes from the system; tests replace it.
var check_services := ConnectionCheck.Services.new()
var _check: ConnectionCheck
## Hears hosts that no probe reaches. Only this node starts and stops it, and its views
## read it.
var announcements := Announcements.new()
## The messages about failed connections that are still being sent. They outlast their
## attempt and its views; a connection to their address and the background end them.
var _reports: Array[TroubleReport] = []
## True while the attempt that the player started may still tell its host of a failure.
var _may_report := false
var _background := false
## The cause the connecting view shows while the attempt is still running.
var _cause := ""
## The addresses that the chosen link lists for its game, the one in front first. They live
## with the attempt and Try again until an offer comes, and are empty for any other choice.
var _candidates: Array[String] = []
## The identifiers known at the choice, by origin, for the chosen address and the others
## listed. They live with the attempt and Try again.
var _host_ids: Dictionary[String, String] = {}
## True once the race has ended and its address was asked: the attempt stays with that one.
var _settled := false
var _race: AddressRace
@onready var _way: WayBack = $WayBack
@onready var _panel: SessionPanel = $Panel
@onready var _button: Button = $Settings
@onready var _hosts: HostsScreen = $HostsScreen
@onready var _connecting: ConnectingView = $ConnectingView
@onready var _help: ConnectionHelp = $ConnectionHelp
@onready var _selection: PlayerSelection = $PlayerSelection


func _ready() -> void:
	_remember_window()
	get_window().size_changed.connect(_remember_window)
	_settling = Timer.new()
	_settling.one_shot = true
	_settling.timeout.connect(_guard.settled)
	add_child(_settling)
	_selection.cancelled.connect(_leave)
	_selection.join.connect(_join)
	_selection.retry.connect(_retry_offer)
	_hosts._scanner.handles_back = false
	_hosts.settings = PlayerSettings.new()
	_hosts.saved_hosts = SavedHosts.new()
	announcements.now_ms = func() -> int: return check_services.now_ms()
	add_child(announcements)
	_hosts.announcements = announcements
	_hosts.host_selected.connect(_connect_host)
	_connecting.cancelled.connect(_leave)
	_help.connect_requested.connect(_connect_again)
	_help.back_requested.connect(return_to_hosts.bind(""))
	session_ready.connect(_start)
	settings_requested.connect(_toggle_panel)
	back_requested.connect(_toggle_panel)
	fullscreen_requested.connect(_toggle_fullscreen)
	_button.pressed.connect(_toggle_panel)
	Input.joy_connection_changed.connect(_pad_connection)
	_panel.resume.connect(_toggle_panel)
	_panel.leave.connect(_leave)
	_panel.change_rate.connect(_change_rate)
	_panel.change_picture_resolution.connect(_set_picture_resolution)
	_panel.change_moving_effects.connect(_set_moving_effects)
	_panel.change_moving_particles.connect(_set_moving_particles)
	_panel.change_moving_background.connect(_set_moving_background)
	_panel.change_sound.connect(_set_sound)
	_panel.change_sound_volume.connect(_set_sound_volume)
	_panel.resized.connect(_place_button)
	_connecting.back_requested.connect(_leave)
	_connecting.relaid.connect(_fit_notes)
	_selection.loaded.connect(_connecting.end_steps)
	%ConnectingWarning.minimum_size_changed.connect(_fit_notes)
	%ConnectingWarning.visibility_changed.connect(_fit_notes)
	_connecting.get_node("SafeArea").resized.connect(_fit_notes)
	_selection.visibility_changed.connect(_cover_connecting)
	_help.visibility_changed.connect(_cover_connecting)
	%ConnectingWarning.add_theme_color_override("font_color", _connecting.get_theme_color("all_seats", "Couch"))
	_panel.visibility_changed.connect(_cover_screens)
	var parents: Array[Container] = [_hosts.get_node("%Header"), _hosts._scanner.get_node("SafeArea/Margin/Column/Buttons"),
		_help.get_node("%RetryRow"), _selection.get_node("%Header")]
	for view: ConnectingView in [_connecting, _way]:
		var actions := HBoxContainer.new()
		actions.alignment = BoxContainer.ALIGNMENT_CENTER
		view.get_node("SafeArea/Margin/Center").add_child(actions)
		view.get_node("%Cancel").reparent(actions, false)
		parents.append(actions)
	for parent: Container in parents:
		var button := _button.duplicate(0) as Button
		button.name = "Settings"
		parent.add_child(button)
		button.custom_minimum_size = Vector2.ONE * button.get_theme_constant("touch", "Couch")
		button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		button.pressed.connect(_toggle_panel)
		button.show()
	if OS.has_feature("mobile"):
		var timer := Timer.new()
		timer.timeout.connect(_check_safe_area)
		add_child(timer)
		timer.start(CUTOUT_CHECK)
	_add_extension()
	_hosts.present("")
	_listen()


func _process(_delta: float) -> void:
	# Dismissing the keyboard after a rotation may leave the window size unchanged.
	if _window_obscured:
		_remember_window()
	_send_reports()
	_listen()


func _add_extension() -> void:
	if not ResourceLoader.exists(EXTENSION):
		return
	var script := load(EXTENSION) as GDScript
	if script == null or not script.can_instantiate() \
			or not ClassDB.is_parent_class(script.get_instance_base_type(), &"Node"):
		print("[extension] skipped, not a Node script that loads: " + EXTENSION)
		return
	_extension = script.new()
	add_child(_extension)


## A picture lives as long as its attempt, so it ends once, just before it is freed. The one
## kept during a reconnect still stands when the next one starts.
func _picture_made(attempt: Attempt) -> void:
	var view := attempt.image
	if _extension.has_method(&"view_ended"):
		view.tree_exiting.connect(Callable(_extension, &"view_ended").bind(view), CONNECT_ONE_SHOT)
	if _extension.has_method(&"view_started"):
		_extension.call(&"view_started", view)


## Announcements are heard from the hosts screen until a session is connected, the help
## view of a failed attempt included, and while a report is being sent; never in the
## background.
func _listen() -> void:
	announcements.set_listening(not _background
		and (_hosts.visible or _help.visible or (_host != null and not _playing) or not _reports.is_empty()))


## A TCP connection that timed out or was refused is told to a host that announces itself,
## once for each attempt.
func _probed(address: String, port: int, result: String) -> void:
	if result == "ok":
		_drop_reports("%s:%d" % [address, port])
	elif _may_report and result in HostMessages.TROUBLE_CODES:
		var report := TroubleReport.new(announcements, address, port, result, _host.origin)
		if report.tick(check_services.now_ms()):
			_may_report = false
			_reports.append(report)


func _send_reports() -> void:
	var now := check_services.now_ms()
	for report: TroubleReport in _reports.duplicate():
		if not report.tick(now):
			_reports.erase(report)


## Ends what is still to be said about `reached`, an origin or an address with its port,
## or about every host.
func _drop_reports(reached := "") -> void:
	var at := reached.substr(reached.find("://") + 3) if reached.contains("://") else reached
	for report: TroubleReport in _reports.duplicate():
		if reached.is_empty() or reached == report.origin or at == "%s:%d" % [report.address, report.port]:
			report.stop()
			_reports.erase(report)


## True when the offer request ended in a way that shows that its connection was made. The
## two results are those of a connection that broke before any status.
static func _reached(offer: Dictionary) -> bool:
	return offer.get("ok", false) or offer.has("status") \
		or offer.get("result") in [HTTPRequest.RESULT_CONNECTION_ERROR, HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR] \
		or offer.get("error") not in ["unavailable", "cancelled", "invalid_request"]


func _fit_notes() -> void:
	_connecting.fit_notes(%ConnectingNotes, %ConnectingWarning)


func _cover_connecting() -> void:
	_way.cover(_panel.visible)
	_connecting.cover(_selection.visible or _help.visible or _panel.visible)


## A phone that turns from one landscape to the other keeps the window's size, and
## Godot reports nothing. Every screen refits when the window has moved.
func _check_safe_area() -> void:
	var area := Layout.safe_rect(_panel)
	if area != _safe_area:
		_safe_area = area
		propagate_notification(NOTIFICATION_WM_POSITION_CHANGED)


func return_to_hosts(reason: String) -> void:
	_way._seat_retry.clear()
	_end_connection()
	_help.dismiss()
	_hosts.present(reason)


func _end_connection() -> void:
	_epoch += 1
	_drop_race()
	_drop_check()
	_preference = ""
	_joining_as = ""
	_player_id = ""
	_selection_reason = ""
	_choosing = false
	_selection.discard_draft()
	_selected_seat = ""
	_abandon_offer()
	_drop_attempt()
	_guard.session_over()
	_suspended = false
	_way.finish()
	_hold_landscape(false)
	if _previous_mode >= 0:
		get_window().mode = _previous_mode
		_previous_mode = -1
	if _host != null:
		_host.queue_free()
		_host = null
	_connecting.hide()


## Asks which of the link's addresses takes a connection, before anything is requested.
func _start_race(host: SessionHost, since_ms: int) -> void:
	_drop_race()
	_race = AddressRace.new()
	_race.services = check_services
	_race.finished.connect(_raced.bind(since_ms, _epoch))
	_race.opened.connect(_drop_reports)
	# The host's child, as the check is.
	host.add_child(_race)
	_race.begin(_candidates, since_ms)


func _drop_race() -> void:
	if _race != null:
		_race.cancel()
		_race.queue_free()
		_race = null


func _raced(origin: String, since_ms: int, epoch: int) -> void:
	if epoch != _epoch or _suspended:
		return
	_drop_race()
	var host := _host
	host.origin = origin
	host.shaders_refused = _guard.refuses(origin)
	# A link's host is named by its address, which is now the winner's.
	if _host_name in _candidates and _host_name != origin:
		_host_name = origin
		_connecting.rename(_host_name)
	_warn(WebTransport.remembered(origin))
	_settled = true
	_request(host, since_ms)


func _start_check(host: SessionHost, since_ms: int) -> void:
	_drop_check()
	var saved_name := ""
	var saved_id := ""
	for saved: Dictionary in _hosts.saved_hosts.list():
		if saved.origin == host.origin:
			saved_id = saved.get("id", "")
			if saved.name != host.origin:
				saved_name = saved.name
	_check = ConnectionCheck.new()
	_check.services = check_services
	_check.announcements = announcements
	_check.begin(host.origin, saved_name, since_ms, saved_id)
	_check.probed.connect(_probed)
	_check.interim.connect(_still_trying)
	_check.finished.connect(_explain.bind(_epoch))
	# The host's child: this also runs as the app comes back, while the tree is telling
	# this screen so and takes no new child here.
	host.add_child(_check)


func _drop_check() -> void:
	if _check != null:
		_check.cancel()
		_check.queue_free()
		_check = null
	if not _cause.is_empty():
		_cause = ""
		if is_instance_valid(_host):
			_warn(WebTransport.remembered(_host.origin))


func _still_trying(report: Dictionary) -> void:
	if _way.active:
		return
	# A player on another network can act now, so the whole view does not wait for the
	# attempt, which goes on behind it. A view that is open, after a return to the app,
	# stays while the cause does.
	if _help.visible:
		if report.code == _help.report.code:
			_help.revise(report, true)
			return
		_help.dismiss()
	elif report.elsewhere:
		_help.present(report, _host_name, true)
		return
	_cause = Texts.t("help.still_trying", {"cause": ConnectionHelp.cause(report)})
	_warn(WebTransport.remembered(_host.origin))


func _explain(report: Dictionary, epoch: int) -> void:
	if epoch != _epoch or _suspended:
		return
	var host_name := _host_name
	_end_connection()
	if _help.visible:
		_help.revise(report)
	else:
		_help.present(report, host_name)


## The help view can ask while an attempt still runs behind it, which ends first.
func _connect_again(origin: String, host_name: String) -> void:
	# Try again asks for the address the view explains, and keeps the list. The view's
	# other action names one address of its own.
	var listed: Array[String] = []
	var ids: Dictionary[String, String] = {}
	if origin == _help.report.get("origin"):
		listed = _candidates
		ids = _host_ids
	elif origin == _help.report.get("moved", {}).get("origin") and _help.report.moved.has("id"):
		ids[origin] = _help.report.moved.id
	if _host != null:
		_end_connection()
	_connect_host(origin, host_name, listed, ids)


## The identifier to save beside `origin`: the one it announces now, or else the one that
## the check's search heard, or else the one known at the choice.
func _heard_id(origin: String, searched: String) -> String:
	for heard: Dictionary in announcements.heard():
		if heard.info.origin == origin:
			return heard.info.id
	return searched if not searched.is_empty() else _host_ids.get(origin, "")


func _connect_host(origin: String, host_name: String, listed: Array[String] = [],
		ids: Dictionary[String, String] = {}) -> void:
	if _host != null:
		return
	if listed.is_empty() and not _hosts.selected_others.is_empty():
		listed = [origin]
		for other: String in _hosts.selected_others:
			if other not in listed:
				listed.append(other)
	_candidates = listed
	_host_ids = ids if not ids.is_empty() else _hosts.selected_ids
	_settled = false
	_may_report = true
	_way.connecting(origin)
	_help.dismiss()
	_keep_on = DisplayServer.screen_is_kept_on()
	_host_name = host_name
	_hosts.dismiss()
	var host := SessionHost.new(origin if listed.is_empty() else listed[0])
	_host = host
	add_child(host)
	host.shaders_refused = _guard.refuses(host.origin)
	_warn(WebTransport.remembered(host.origin))
	_connecting.present(host_name)
	# A join that follows the offer by itself asks for no list of players. So does the
	# retry of a join for a seat, which keeps its name.
	var joins: bool = not _joining_as.is_empty() \
			or (_hosts.settings.auto_join and not _hosts.settings.session_name.is_empty())
	_connecting.connecting_steps(not joins)
	_fetch(host)


## The connecting view's lines about this host. `note` is about the stream's connection.
func _warn(note: String) -> void:
	var warnings := PackedStringArray()
	if not _cause.is_empty():
		warnings.append(_cause)
	if not _host.is_secure():
		warnings.append(Texts.t("hosts.unencrypted"))
	if _host.shaders_refused:
		warnings.append(SHADERS_REFUSED)
	if not note.is_empty():
		warnings.append(note)
	%ConnectingWarning.visible = not warnings.is_empty()
	%ConnectingWarning.text = "\n".join(warnings)


## One attempt at the host. Of a link's several addresses, one is picked first.
func _fetch(host: SessionHost) -> void:
	var since_ms := check_services.now_ms()
	if _candidates.size() > 1 and not _settled:
		_start_race(host, since_ms)
	else:
		_request(host, since_ms)


func _request(host: SessionHost, since_ms: int) -> void:
	var epoch := _epoch
	var enabled := OS.get_environment("COUCHCLIENT_SESSION_B") != "0"
	var installed := ["stream", "profile", "movement", "dragContinuity", "streamIdentity"] if enabled else ["stream"]
	installed.append("players")
	installed.append("aspect")
	if OS.get_environment("COUCHCLIENT_HOST_SHADERS") != "0" and not host.shaders_refused:
		installed.append("hostShaders")
	if WebTransport.asks(host.origin):
		installed.append("webTransport")
	if Sound.can_play():
		installed.append("audio")
	var preferred := _hosts.settings.preferred_layer() if _preference.is_empty() else _preference
	var maximum := "B" if enabled and preferred != "C" else "C"
	if host.is_secure() and enabled and OS.get_environment("COUCHCLIENT_SESSION_A") != "0":
		installed.append("prediction")
		if preferred == "A":
			maximum = "A"
	_start_check(host, since_ms)
	var offer: Dictionary = await host.start(installed, maximum, func() -> bool: return epoch == _epoch)
	if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
		return
	if _panel.visible:
		_panel.refresh_other_page(host)
	if _reached(offer):
		# This attempt has nothing to report, and nor has an earlier one of this host.
		_may_report = false
		_drop_reports(host.origin)
	if not offer.get("ok", false):
		var message := ConnectionCheck.kept_message(offer)
		if offer.get("error") == "seat_unavailable" and (offer.has("text") or offer.has("otherPage") or _way.active):
			_drop_check()
			_help.dismiss()
			var code: String = offer.get("code", "")
			_way.refused(code, SessionHost.refusal_text(code, offer.get("text", message)))
			return
		if _way.active:
			_drop_check()
			_way.retry()
			return
		if message.is_empty():
			_check.fail(offer)
			# The probes may still run, but the attempt behind the help view has ended.
			if _check != null and _help.visible:
				_help.revise(_help.report)
		else:
			return_to_hosts(message)
		return
	# The address gave an offer: a later Try again asks it alone, as a reconnect does.
	_candidates = []
	# Cancelling keeps what the check's search heard of this address.
	_check.cancel()
	var searched := _check.heard_id
	_drop_check()
	_help.dismiss()
	_hosts.saved_hosts.remember(host.origin, _host_name, _heard_id(host.origin, searched))
	_way.offered()
	_offer = offer
	_offered_generation = offer.viewGeneration
	if _way.active or not _panel.visible:
		_use_offer()


func _use_offer() -> void:
	var settings := _hosts.settings
	var automatic := not _choosing and settings.auto_join and not settings.session_name.is_empty()
	if not _joining_as.is_empty() or (_selection_reason.is_empty() and automatic):
		_join(_player_id if _offer.get("players", false) else "")
	else:
		var listed: bool = _offer.get("players", false)
		# The steps go on while the list loads, and end with it.
		var awaiting := listed and _connecting.is_stepping()
		if awaiting:
			_connecting.offered()
		else:
			_connecting.end_steps()
		_selection.present(settings, _host, listed, _selection_reason, _choosing, awaiting)
		_choosing = true


func _join(player_id: String) -> void:
	if _suspended:
		return
	if _joining_as.is_empty():
		_joining_as = _hosts.settings.session_name
	if _joining_as.is_empty():
		return
	_selection_reason = ""
	_choosing = false
	_selection.discard_draft()
	_player_id = player_id
	_hold_landscape(true)
	if _offer.is_empty():
		_retry_offer()
		if not _way.active:
			_connecting.joining_steps(_joining_as)
	else:
		_choose(_offer.selected)


func _retry_offer() -> void:
	var waiting := _selection.waits_for_access()
	_selection.dismiss()
	_connecting.present(_host_name)
	# A wait for access keeps its quiet view, and so does a way back.
	if not waiting and not _way.active:
		_connecting.connecting_steps(_joining_as.is_empty())
	_fetch(_host)


func _abandon_offer() -> void:
	# Freeing the host stops its requests without waking _choose. Resume it
	# now, after the epoch changed, so it releases both files.
	var pending := _downloads
	_downloads = []
	for download: Download in pending:
		download.cancel()
	if _profile != null:
		_profile.free()
		_profile = null
	_offer = {}
	_selection.dismiss()
	if _offered_generation != 0 and is_instance_valid(_host):
		_host.core.call(&"call_value", "session_event", JSON.stringify({
			"viewGeneration": _offered_generation, "event": {"type": "disconnect"}}))
	_offered_generation = 0


# Either file can be ready immediately. Start both reads before waiting, but
# always decide whether the controls work before considering prediction.
class Download extends RefCounted:
	signal finished
	var result: Dictionary

	func start(host: SessionHost, kind: String, spec: Dictionary, minor := 0) -> void:
		_finish(await host.artifact(kind, spec, minor))

	func cancel() -> void:
		_finish({"error": "cancelled"})

	func _finish(reply: Dictionary) -> void:
		if not result.is_empty():
			return
		result = reply
		finished.emit()


func _choose(layer: String) -> void:
	var offer := _offer
	_offer = {}
	_selection.dismiss()
	if not _way.active:
		_connecting.joining_steps(_joining_as)
	var epoch := _epoch
	var host := _host
	_preference = layer
	if layer != "C":
		var minor := int(offer.get("minor", 0))
		var controls := Download.new()
		var prediction := Download.new()
		_downloads = [controls, prediction]
		controls.start(host, "profile", offer.available[1], minor)
		if layer == "A" and not controls.result.has("error"):
			prediction.start(host, "predictor", offer.available[2])
		if controls.result.is_empty():
			await controls.finished
		if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
			return
		var active := Profile.new()
		if not active.start(offer.viewGeneration, controls.result.get("bytes", PackedByteArray()),
				offer.get("dragContinuity", false), minor, offer.get("gameId", "")):
			active.free()
			active = null
		elif layer == "A":
			# Cancelling an HTTPRequest does not resume the suspended coroutine.
			# Keep ownership explicit through cancellation and tree exit.
			_profile = active
			if prediction.result.is_empty():
				await prediction.finished
			if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
				return
			if prediction.result.has("error") or not active.enable_prediction(prediction.result.bytes):
				_preference = "B"
				_connecting.report(Texts.t("join.extra"))
		_downloads.clear()
		_profile = active
	if not _selected_seat.is_empty() and (_profile == null or not _profile.has_seat(_selected_seat)):
		if _profile != null:
			_profile.free()
			_profile = null
		_offer = offer
		_way.choose_again(Attempt.SEAT_UNAVAILABLE)
		return
	if _profile == null:
		_preference = "C"
	if offer.selected != _preference:
		var reply: Dictionary = host.core.call(&"call_value", "session_event", JSON.stringify({
			"viewGeneration": offer.viewGeneration, "event": {"type": "fallback", "layer": _preference}}))
		if not reply.get("ok", false):
			return_to_hosts(Texts.t("join.cannot_start_live_view"))
			return
		offer.selected = _preference
		if _preference == "C":
			_connecting.report(Texts.t("join.view"))
	_offered_generation = 0
	session_ready.emit(host, offer)


class Display:
	var mobile := OS.has_feature("mobile")

	func hold_landscape(on: bool) -> void:
		DisplayServer.screen_set_orientation(
			DisplayServer.SCREEN_SENSOR_LANDSCAPE if on else DisplayServer.SCREEN_SENSOR)

	func screen_size(window: Window) -> Vector2i:
		return DisplayServer.screen_get_size(window.current_screen)

	func keyboard_visible() -> bool:
		return DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD) \
			and DisplayServer.virtual_keyboard_get_height() > 0

	func typing(viewport: Viewport) -> bool:
		var focused := viewport.gui_get_focus_owner()
		return focused is LineEdit or focused is TextEdit


func _auto_fullscreen() -> bool:
	return not display.mobile and _previous_mode < 0


# The keyboard can already be open at join, for example after editing a name.
# Android can report a keyboard left over from an app that was closed while typing, and keeps
# doing so until the next one moves. Before a text field had the focus there is none.
func _remember_window() -> void:
	_window_obscured = display.keyboard_visible()
	_typed = _typed or _window_obscured and display.typing(get_viewport())
	_window_obscured = _window_obscured and _typed
	if _window_obscured:
		return
	_unobscured_box = get_window().size
	_turning = _turning and _unobscured_box.x < _unobscured_box.y
	if _attempt != null:
		_attempt.picture_resized()


## In landscape from the start of a join until the game is left. Elsewhere the screen turns
## with the phone, unless the player locked its rotation.
func _hold_landscape(on: bool) -> void:
	if not display.mobile or _landscape == on:
		return
	_landscape = on
	_turning = on and _unobscured_box.x < _unobscured_box.y
	display.hold_landscape(on)


func _picture_box() -> Vector2i:
	# The TextureRect fills the window even when settings cover part of it.
	# Before the first desktop picture, anticipate the switch in _submitted.
	if _auto_fullscreen():
		return display.screen_size(get_window())
	# The join can go out before the phone has turned.
	if _turning:
		return Vector2i(_unobscured_box.y, _unobscured_box.x)
	return _unobscured_box


func _start(host: SessionHost, offer: Dictionary) -> void:
	_anchor = offer.settingsAnchor
	_attempt = Attempt.new()
	_attempt.picture_box = _picture_box
	_attempt.now_ms = check_services.now_ms
	add_child(_attempt)
	move_child(_attempt, 0)
	_way.watch(_attempt)
	_attempt.submitted.connect(_submitted)
	if _extension != null:
		_attempt.picture_made.connect(_picture_made.bind(_attempt))
	if host.host_shaders:
		_attempt.opening.connect(_guard.starting.bind(host.origin))
	_attempt.access_changed.connect(_panel.refresh)
	_attempt.settings_changed.connect(_panel.refresh)
	_attempt.noted.connect(_noted)
	_attempt.sound.changed.connect(_panel.refresh)
	_attempt.sound.set_volume(_hosts.settings.sound_volume)
	_attempt.sound.wish(_hosts.settings.sound and Sound.can_play())
	host.picture_resolution = _hosts.settings.picture_resolution
	host.static_shaders = not _hosts.settings.moving_effects
	host.static_particles = not _hosts.settings.moving_particles
	host.static_background = not _hosts.settings.moving_background
	_attempt.downgraded.connect(_downgraded)
	_attempt.prediction_disabled.connect(func(): _preference = "B")
	var active := _profile
	_profile = null
	_attempt.start(host, offer, _joining_as, active, _selected_seat, _player_id)


func _noted() -> void:
	_warn(_attempt.transport.note)
	_panel.refresh()


func _downgraded() -> void:
	_preference = "C"
	if _panel.close():
		_way.change_layer()
	_place_button()


func _set_picture_resolution(value: float) -> void:
	_hosts.settings.save_picture_resolution(value)
	if _attempt != null:
		_attempt.host.picture_resolution = _hosts.settings.picture_resolution
		if is_instance_valid(_attempt.view):
			_attempt.view.backing_scale = _attempt.host.picture_resolution
	_panel.refresh()


func _set_moving_effects(on: bool) -> void:
	_hosts.settings.save_moving_effects(on)
	if _attempt != null:
		_attempt.host.static_shaders = not on
		if is_instance_valid(_attempt.view):
			_attempt.view.static_shaders = not on
	_panel.refresh()


func _set_moving_particles(on: bool) -> void:
	_hosts.settings.save_moving_particles(on)
	if _attempt != null:
		_attempt.host.static_particles = not on
		if is_instance_valid(_attempt.view):
			_attempt.view.static_particles = not on
	_panel.refresh()


func _set_moving_background(on: bool) -> void:
	_hosts.settings.save_moving_background(on)
	if _attempt != null:
		_attempt.host.static_background = not on
		if is_instance_valid(_attempt.view):
			_attempt.view.static_background = not on
	_panel.refresh()


func _set_sound(on: bool) -> void:
	_hosts.settings.save_sound(on)
	if _attempt != null:
		_attempt.sound.wish(on)
	_panel.refresh()


func _set_sound_volume(percent: int) -> void:
	_hosts.settings.save_sound_volume(percent)
	if _attempt != null:
		_attempt.sound.set_volume(percent)
	_panel.refresh()


func _submitted() -> void:
	var layer_changed := _panel.close()
	_playing = true
	if _turning:
		# A window beside another app does not turn. From here on its real shape counts.
		_turning = false
		_attempt.picture_resized()
	_way.finish()
	_connecting.hide()
	if _auto_fullscreen():
		_previous_mode = get_window().mode
		get_window().mode = Window.MODE_FULLSCREEN
	DisplayServer.screen_set_keep_on(_hosts.settings.keep_screen_on)
	_place_button()
	_guard.played()
	_settling.start(ShaderGuard.SETTLE_SECONDS)
	if layer_changed:
		_way.change_layer()


func _place_button() -> void:
	if not (_playing or (_way.active and not _way.visible)) or _panel.visible or _panel.confirmation.visible:
		_button.hide()
		return
	var area := Layout.safe_rect(_panel)
	var factor := minf(area.size.x / 440, area.size.y / 400)
	var touch: float = _button.get_theme_constant("touch", "Couch")
	_button.size = _button.get_combined_minimum_size().max(Vector2(touch, touch))
	_button.scale = Vector2.ONE * factor
	var room := area.size - _button.size * factor
	var x := 0.0 if _anchor.ends_with("left") else (0.5 if _anchor.ends_with("center") else 1.0)
	_button.position = area.position + room * Vector2(x, 0 if _anchor.begins_with("top") else 1)
	_button.show()


func _change_rate(rate: int) -> void:
	_attempt.event({"type": "settings", "values": {"refreshRate": rate}})


## The panel owns focus and input while open, including over the scanner.
func _cover_screens() -> void:
	if _playing:
		return
	# A pasted or scanned name must not take the player out of Settings.
	_hosts.resolver.set_process(not _panel.visible)
	_hosts._scanner.resolver.set_process(not _panel.visible)
	for screen: Control in [_hosts, _hosts._scanner, _selection, _help]:
		screen.set_process_input(not _panel.visible)
		screen.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED if _panel.visible \
				else Control.FOCUS_BEHAVIOR_INHERITED
	_cover_connecting()
	if not _panel.visible:
		if _hosts.visible:
			_hosts.refresh_settings()
		_selection.refresh_settings()
		if is_instance_valid(_before_panel) and _before_panel.is_visible_in_tree() \
				and _before_panel.focus_mode != Control.FOCUS_NONE:
			_before_panel.grab_focus()
		elif _selection.visible:
			_selection.focus_default()
		_before_panel = null


func _toggle_panel() -> void:
	if _panel.confirmation.visible:
		_panel.confirmation.dismiss()
	elif _panel.visible:
		var layer_changed := _panel.close()
		if _playing:
			DisplayServer.screen_set_keep_on(_hosts.settings.keep_screen_on)
		if layer_changed:
			_way.change_layer()
		# A screen that waits for its first list has this offer already, and appears by itself.
		elif not _offer.is_empty() and not _selection.visible and not _selection.is_awaiting():
			_use_offer()
	else:
		if _attempt != null:
			_attempt.cancel_input()
		_before_panel = get_viewport().gui_get_focus_owner()
		_panel.open(_attempt if _playing else null, _hosts.settings, _host != null and not _host.is_secure(),
				_selection.settings_draft(), _host)
	_place_button()


func _toggle_fullscreen() -> void:
	if _attempt == null:
		return
	_attempt.cancel_input()
	if not _playing:
		return
	var window := get_window()
	window.mode = Window.MODE_WINDOWED if window.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN


func _leave() -> void:
	if _attempt != null:
		_attempt.cancel_input()
		_attempt.event({"type": "leave"})
	else:
		return_to_hosts("")


func _drop_attempt() -> void:
	_edge_finger = -1
	_consumed.clear()
	_sticks.clear()
	# A disconnect can close Settings before the player does.
	if _panel.close():
		_preference = ""
	_panel.unload()
	_button.hide()
	_playing = false
	if _attempt != null:
		if _attempt != _way.retained:
			_attempt.queue_free()
		_attempt = null
		if is_instance_valid(_host):
			_warn(WebTransport.remembered(_host.origin))
	_settling.stop()
	_guard.settled()
	DisplayServer.screen_set_keep_on(_keep_on)


func _input(event: InputEvent) -> void:
	# Escape also leaves a connection that has no picture yet. A screen over it has its own.
	var connecting := _host != null and _connecting.visible and not _selection.visible and not _help.visible
	if (_way.active or connecting) and not _panel.visible and (event.is_action_pressed(&"ui_cancel") or
			(event is InputEventJoypadButton and event.button_index == JOY_BUTTON_B and event.pressed)):
		get_viewport().set_input_as_handled()
		_leave()
		return
	if not _playing or not _focused or _suspended:
		return
	if event is InputEventJoypadButton and _stick_shortcut(event):
		get_viewport().set_input_as_handled()
		return
	if _hosts.edge_settings and _edge_gesture(event):
		get_viewport().set_input_as_handled()
		return
	if OS.has_feature("mobile") or not event is InputEventKey:
		return
	var key: Key = event.keycode if event.keycode else event.physical_keycode
	if key == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		if event.pressed and not event.echo:
			if _panel.visible or _panel.confirmation.visible:
				_toggle_panel()
			else:
				_attempt.cancel_input()
				_panel.ask_leave()
	elif _consumed.has(key):
		if not event.pressed:
			_consumed.erase(key)
		get_viewport().set_input_as_handled()
	elif event.pressed and not event.echo and event.ctrl_pressed and event.shift_pressed and event.alt_pressed \
			and not event.meta_pressed and key in [KEY_S, KEY_F]:
		get_viewport().set_input_as_handled()
		_consumed[key] = true
		if key == KEY_S:
			settings_requested.emit()
		else:
			fullscreen_requested.emit()


func _pad_connection(device: int, connected: bool) -> void:
	if not connected:
		_sticks.erase(Vector2i(device, JOY_BUTTON_LEFT_STICK))
		_sticks.erase(Vector2i(device, JOY_BUTTON_RIGHT_STICK))
		if _attempt != null:
			_attempt.release_pad(device)


## The first press goes through immediately. Opening Settings releases it
## with the rest of the game's input. Consume the closing press here too,
## before the newly uncovered game can receive it in _unhandled_input.
func _stick_shortcut(event: InputEventJoypadButton) -> bool:
	var button := event.button_index
	if button != JOY_BUTTON_LEFT_STICK and button != JOY_BUTTON_RIGHT_STICK:
		return false
	var id := Vector2i(event.device, button)
	if not event.pressed:
		var consumed: bool = _sticks.get(id, false)
		_sticks.erase(id)
		return consumed
	if _sticks.has(id):
		return true
	var opposite := JOY_BUTTON_RIGHT_STICK if button == JOY_BUTTON_LEFT_STICK else JOY_BUTTON_LEFT_STICK
	var other := Vector2i(event.device, opposite)
	if not _sticks.has(other) or _panel.confirmation.visible:
		_sticks[id] = _panel.visible or _panel.confirmation.visible
		return _sticks[id]
	_sticks[id] = true
	_sticks[other] = true
	settings_requested.emit()
	return true


# Reserve a narrow strip at the safe edge on phones without a system Back event.
func _edge_gesture(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		if not event.pressed and event.index == _edge_finger:
			_edge_finger = -1
			return true
		if event.pressed and _edge_finger < 0 and not _panel.visible and not _panel.confirmation.visible:
			var area := Layout.safe_rect(_panel)
			if absf(event.position.x - area.position.x) <= area.size.x * 0.025:
				_edge_finger = event.index
				_edge_start = event.position
				return true
	if event is InputEventScreenDrag and event.index == _edge_finger:
		if not _panel.visible and event.position.x - _edge_start.x > Layout.safe_rect(_panel).size.x * 0.12:
			_toggle_panel()
		return true
	return false


func _unhandled_input(event: InputEvent) -> void:
	if _playing and _focused and not _suspended and not _panel.visible and not _panel.confirmation.visible:
		_attempt.forward(event)


func _notification(what: int) -> void:
	# An entry freed before it entered the tree never took the listener as a child.
	if what == NOTIFICATION_PREDELETE and announcements.get_parent() == null:
		announcements.free()
	if not is_node_ready():
		return
	match what:
		NOTIFICATION_APPLICATION_FOCUS_IN, NOTIFICATION_WM_WINDOW_FOCUS_IN:
			_focused = true
		NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT:
			_focused = false
			_edge_finger = -1
			_consumed.clear()
			_sticks.clear()
			if _attempt != null:
				_attempt.cancel_input()
		NOTIFICATION_WM_GO_BACK_REQUEST:
			# A gamepad can report its B as Back too, and one press does one thing.
			if _panel.holds_back_button() or _selection.gamepad.holds_back_button() or _way.gamepad.holds_back_button() \
					or _connecting.gamepad.holds_back_button() or _hosts.gamepad.holds_back_button() \
					or _help.gamepad.holds_back_button():
				return
			if _panel.visible:
				_toggle_panel()
			elif _hosts._scanner.visible:
				_hosts._scanner.cancel()
			elif _help.visible:
				return_to_hosts("")
			elif _playing:
				back_requested.emit()
			elif _host != null:
				_leave()
		NOTIFICATION_APPLICATION_PAUSED:
			_background = true
			_drop_reports()
			_listen()
			if _host == null or _suspended:
				return
			# Behind the help view an attempt that has failed only waits for its cause.
			# Its check stays, to explain after the return, and nothing starts again.
			if _help.visible and _check != null and _check.has_failed():
				return
			_epoch += 1
			_suspended = true
			_way.pause()
			_drop_race()
			_drop_check()
			_abandon_offer()
			if _attempt != null:
				_attempt.cancel_input()
				_attempt.event({"type": "disconnect"})
				if _suspended and not _way.active:
					_connecting.present(_host_name)
		NOTIFICATION_APPLICATION_RESUMED:
			_background = false
			_listen()
			if _suspended:
				_suspended = false
				_way.resume()
		NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE:
			_place_button()


func _exit_tree() -> void:
	_guard.settled()
	if _profile != null:
		_profile.free()
		_profile = null


func _enter_tree() -> void:
	Texts.localize_scene(self)
