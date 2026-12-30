extends Node
## The layered launch scene has no pack or publisher lifecycle.

signal session_ready(host: SessionHost, offer: Dictionary)
signal settings_requested
signal fullscreen_requested
signal back_requested

const SessionHost = preload("res://shell/session/host.gd")
const HostsScreen = preload("res://shell/ui/hosts_screen.gd")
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

## How often, in seconds, a phone looks for a cutout that changed sides.
const CUTOUT_CHECK := 0.25
const SHADERS_REFUSED := "Game effects are off this time. The app closed while they were starting."

var _attempt: Attempt
var _safe_area := Rect2()
var _host_name: String
var _anchor: String
var _previous_mode := -1
var _keep_on := false
var _suspended := false
var _focused := true
var _epoch := 0
var _edge_finger := -1
var _edge_start := Vector2.ZERO
var _retrying := false
var _host: SessionHost
var _preference := ""
var _local_join_confirmed := false
var _selected_seat := ""
var _offer := {}
var _offered_generation := 0
var _profile: Profile
var _guard := ShaderGuard.new()
var _settling: Timer
var _playing: bool = false
var _consumed: Dictionary = {}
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
@onready var _panel: SessionPanel = $Panel
@onready var _button: Button = $Settings
@onready var _hosts: HostsScreen = $HostsScreen
@onready var _connecting: ConnectingView = $ConnectingView
@onready var _help: ConnectionHelp = $ConnectionHelp
var _gamepad := ConnectingView.Gamepad.new()
var _primary: Button


func _ready() -> void:
	_settling = Timer.new()
	_settling.one_shot = true
	_settling.timeout.connect(_guard.settled)
	add_child(_settling)
	%Layers.resized.connect(_fit_layers)
	%JoinPrediction.pressed.connect(_choose.bind("A"))
	%JoinProfile.pressed.connect(_choose.bind("B"))
	%JoinStream.pressed.connect(_choose.bind("C"))
	%CancelJoin.pressed.connect(_leave)
	_hosts.layered = true
	_hosts.settings = PlayerSettings.new()
	_hosts.saved_hosts = SavedHosts.new(true)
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
	_panel.resume.connect(_toggle_panel)
	_panel.leave.connect(_leave)
	_panel.change_rate.connect(_change_rate)
	_panel.change_moving_effects.connect(_set_moving_effects)
	_panel.change_sound.connect(_set_sound)
	_panel.change_sound_volume.connect(_set_sound_volume)
	_panel.resized.connect(_place_button)
	_connecting.back_requested.connect(_leave)
	%ConnectingWarning.minimum_size_changed.connect(_fit_notes)
	%ConnectingWarning.visibility_changed.connect(_fit_notes)
	_connecting.get_node("SafeArea").resized.connect(_fit_notes)
	%Layers.visibility_changed.connect(_cover_connecting)
	_help.visibility_changed.connect(_cover_connecting)
	%Features.resized.connect(_fit_features)
	%List.resized.connect(_fit_features)
	_style_layers()
	if OS.has_feature("mobile"):
		var timer := Timer.new()
		timer.timeout.connect(_check_safe_area)
		add_child(timer)
		timer.start(CUTOUT_CHECK)
	_hosts.present("")
	_listen()


func _process(_delta: float) -> void:
	_send_reports()
	_listen()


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


## The connecting view's warnings take the height of their text, up to the room that
## the message and Cancel leave, and scroll beyond it.
func _fit_notes() -> void:
	var notes: ScrollContainer = %ConnectingNotes
	var column := notes.get_parent() as BoxContainer
	var room: float = (_connecting.get_node("SafeArea") as Control).size.y
	for child: Control in column.get_children():
		if child != notes:
			room -= child.get_combined_minimum_size().y + column.get_theme_constant("separation")
	var warning: Label = %ConnectingWarning
	notes.visible = warning.visible
	notes.custom_minimum_size.y = clampf(warning.get_combined_minimum_size().y, 0, maxf(room, 0))


func _cover_connecting() -> void:
	_connecting.cover(%Layers.visible or _help.visible)


## A phone that turns from one landscape to the other keeps the window's size, and
## Godot reports nothing. Every screen refits when the window has moved.
func _check_safe_area() -> void:
	var area := Layout.safe_rect(_panel)
	if area != _safe_area:
		_safe_area = area
		propagate_notification(NOTIFICATION_WM_POSITION_CHANGED)


func return_to_hosts(reason: String) -> void:
	_end_connection()
	_help.dismiss()
	_hosts.present(reason)


func _end_connection() -> void:
	_epoch += 1
	_drop_race()
	_drop_check()
	_preference = ""
	_local_join_confirmed = false
	_selected_seat = ""
	_abandon_offer()
	_drop_attempt()
	_guard.session_over()
	_suspended = false
	_retrying = false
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
		_connecting.present(_host_name)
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
	_cause = "Still trying. " + ConnectionHelp.cause(report)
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
	_fetch(host)


## The connecting view's lines about this host. `note` is about the stream's connection.
func _warn(note: String) -> void:
	var warnings := PackedStringArray()
	if not _cause.is_empty():
		warnings.append(_cause)
	if not _host.is_secure():
		warnings.append("Unencrypted local connection")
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
	if OS.get_environment("COUCHCLIENT_HOST_SHADERS") != "0" and not host.shaders_refused:
		installed.append("hostShaders")
	if WebTransport.asks(host.origin):
		installed.append("webTransport")
	if Sound.can_play():
		installed.append("audio")
	var maximum := "B" if enabled and _preference != "C" else "C"
	if host.is_secure() and enabled and OS.get_environment("COUCHCLIENT_SESSION_A") != "0":
		installed.append("prediction")
		if _preference.is_empty() or _preference == "A":
			maximum = "A"
	_start_check(host, since_ms)
	var offer: Dictionary = await host.start(installed, maximum, func() -> bool: return epoch == _epoch)
	if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
		return
	if _reached(offer):
		# This attempt has nothing to report, and nor has an earlier one of this host.
		_may_report = false
		_drop_reports(host.origin)
	if not offer.get("ok", false):
		var message := ConnectionCheck.kept_message(offer)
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
	_offer = offer
	_offered_generation = offer.viewGeneration
	var show_picker: bool = offer.selected != "C" and _preference.is_empty()
	if not host.is_secure():
		show_picker = not _local_join_confirmed
	if show_picker:
		%LocalWarning.visible = not host.is_secure()
		%JoinPrediction.visible = offer.selected == "A"
		%JoinProfile.visible = offer.selected != "C"
		var lines := PackedStringArray()
		# In the list, which scrolls: large text must not push the buttons away.
		if host.shaders_refused:
			lines.append(SHADERS_REFUSED)
		var selectable: Array = offer.available.slice(0, {"C": 1, "B": 2, "A": 3}[offer.selected])
		for layer: Dictionary in selectable:
			lines.append({"C": "Live view", "B": "Extra controls", "A": "Prediction"}[layer.layer])
			for feature: Dictionary in layer.features:
				lines.append("  • " + Layout.display_text(feature.label))
		for index in range(1, selectable.size()):
			lines.append(Layout.display_text(selectable[index].fallback))
		%List.text = "\n".join(lines)
		%Features.scroll_vertical = 0
		%Layers.show()
		_fit_layers()
		_primary = {"A": %JoinPrediction, "B": %JoinProfile, "C": %JoinStream}[offer.selected]
		for button: Button in [%JoinPrediction, %JoinProfile, %JoinStream]:
			button.theme_type_variation = &"CouchMainButton" if button == _primary else &""
		_primary.grab_focus()
	else:
		_choose(offer.selected)


func _abandon_offer() -> void:
	if _profile != null:
		_profile.free()
		_profile = null
	_offer = {}
	%Layers.hide()
	if _offered_generation != 0 and is_instance_valid(_host):
		_host.core.call(&"call_value", "session_event", JSON.stringify({
			"viewGeneration": _offered_generation, "event": {"type": "disconnect"}}))
	_offered_generation = 0


func _fit_layers() -> void:
	if not %Layers.visible:
		return
	var area: Control = %Layers.get_node("SafeArea")
	Layout.fit_phone(%Layers, area)
	# A wide screen has the choices beside the text when both still fit, else below it.
	var wide: bool = area.size.x > area.size.y
	var margin := _layer_size("space_6" if wide else "space_4")
	var gap := _layer_size("space_4")
	var within := _layer_size("space_2")
	var width: float = minf(_layer_size("hosts_width"), area.size.x - margin * 2)
	var column: float = (width - gap) / 2
	var needed: float = maxf(_about_height(column, within), _choices_height(within))
	if not wide or %Choices.get_combined_minimum_size().x > column or needed > area.size.y - margin * 2:
		wide = false
		width = minf(_layer_size("panel_min"), area.size.x - margin * 2)
		needed = _about_height(width, within) + gap + _choices_height(within)
		if needed > area.size.y:
			# Closer spacing, rather than an action or the warning off the screen.
			gap = _layer_size("space_1")
			within = gap
			needed = _about_height(width, within) + gap + _choices_height(within)
		if needed > area.size.y:
			# A narrower side margin gives the text longer lines, so fewer of them.
			margin = _layer_size("space_4")
			width = minf(_layer_size("panel_min"), area.size.x - margin * 2)
			needed = _about_height(width, within) + gap + _choices_height(within)
	_space_layers(gap, within)
	%Picker.vertical = not wide
	# Larger text takes a taller box, so that the list keeps some lines. The margin
	# gives way before the warning or an action leaves the screen.
	var text_scale: float = float(%Picker.get_theme_default_font_size()) / _layer_size("text_m")
	var height: float = maxf(minf(_layer_size("panel_min") * text_scale, area.size.y - margin * 2),
		minf(needed, area.size.y))
	var room := Vector2(width, height)
	# Offsets rather than a size: wrapped text is very tall until it has a width, and a size
	# set then would stay.
	%Picker.set_begin((area.size - room) / 2)
	%Picker.set_end((area.size + room) / 2)


## The least height of the text side at a width: the whole title and warning, and a
## touch height of the list.
func _about_height(width: float, spacing: int) -> float:
	var height: float = %Features.get_combined_minimum_size().y
	for label: Label in [%About.get_node("Title"), %LocalWarning]:
		if not label.visible:
			continue
		var font := label.get_theme_font("font")
		var font_size := label.get_theme_font_size("font_size")
		var text := font.get_multiline_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, width, font_size).y
		var lines := roundi(text / font.get_height(font_size))
		height += ceilf(text + maxi(lines - 1, 0) * label.get_theme_constant("line_spacing")) + spacing
	return height


func _choices_height(spacing: int) -> float:
	var height := -spacing
	for button: Button in %Choices.get_children():
		if button.visible:
			height += ceili(button.get_combined_minimum_size().y) + spacing
	return height


func _space_layers(between: int, within: int) -> void:
	%Picker.add_theme_constant_override("separation", between)
	for box: BoxContainer in [%About, %Choices]:
		box.add_theme_constant_override("separation", within)


func _layer_size(value: String) -> int:
	return %Layers.get_theme_constant(value, "Couch")


func _style_layers() -> void:
	%Layers.color = %Layers.get_theme_color("ground", "Couch")
	for warning: Label in [%LocalWarning, %ConnectingWarning]:
		warning.add_theme_color_override("font_color", %Layers.get_theme_color("all_seats", "Couch"))
	_space_layers(_layer_size("space_4"), _layer_size("space_2"))
	for control: Control in [%Features, %JoinPrediction, %JoinProfile, %JoinStream, %CancelJoin]:
		control.custom_minimum_size.y = _layer_size("touch")


## A list too long to show whole takes focus, so that up and down can read it.
func _fit_features() -> void:
	var features: ScrollContainer = %Features
	var long: bool = %List.get_combined_minimum_size().y > features.size.y
	var focused: bool = features.has_focus()
	features.focus_mode = Control.FOCUS_ALL if long else Control.FOCUS_NONE
	if focused and not long:
		_primary.grab_focus()


## Up and down scroll the focused list, and leave it from its ends.
func _scroll_features(event: InputEvent) -> bool:
	var features: ScrollContainer = %Features
	if not features.has_focus():
		return false
	var bar := features.get_v_scroll_bar()
	for move: StringName in [&"ui_up", &"ui_down"]:
		if not event.is_action_pressed(move, true):
			continue
		var up: bool = move == &"ui_up"
		if (up and bar.value <= 0) or (not up and bar.value >= bar.max_value - bar.page):
			return false
		# A tilted stick reports again and again, and scrolls once for each tilt.
		if not event is InputEventJoypadMotion or Input.is_action_just_pressed_by_event(move, event):
			features.scroll_vertical += _layer_size("row") * (-1 if up else 1)
		get_viewport().set_input_as_handled()
		return true
	return false


func _choose(layer: String) -> void:
	if _offer.is_empty() or _suspended:
		return
	if not _host.is_secure():
		if layer == "A" or (layer == "B" and _offer.selected == "C"):
			return
		_local_join_confirmed = true
	var offer := _offer
	_offer = {}
	%Layers.hide()
	var epoch := _epoch
	var host := _host
	_preference = layer
	if layer != "C":
		_connecting.report("Loading controls…")
		var minor := int(offer.get("minor", 0))
		var data := await host.artifact("profile", offer.available[1], minor)
		if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
			return
		var active := Profile.new()
		if not active.start(offer.viewGeneration, data.get("bytes", PackedByteArray()),
				offer.get("dragContinuity", false), minor, offer.get("gameId", "")):
			active.free()
			active = null
		elif layer == "A":
			_connecting.report("Loading prediction…")
			# Cancelling an HTTPRequest does not resume the suspended coroutine.
			# Keep ownership explicit through cancellation and tree exit.
			_profile = active
			var guest := await host.artifact("predictor", offer.available[2])
			if epoch != _epoch or _suspended or not is_instance_valid(host) or host != _host:
				return
			if guest.has("error") or not active.enable_prediction(guest.bytes):
				_preference = "B"
				_connecting.report("Joining with extra controls…")
		_profile = active
	if not _selected_seat.is_empty() and (_profile == null or not _profile.has_seat(_selected_seat)):
		if _profile != null:
			_profile.free()
			_profile = null
		return_to_hosts("The selected seat is unavailable. Choose the host again.")
		return
	if _profile == null:
		_preference = "C"
	if offer.selected != _preference:
		var reply: Dictionary = host.core.call(&"call_value", "session_event", JSON.stringify({
			"viewGeneration": offer.viewGeneration, "event": {"type": "fallback", "layer": _preference}}))
		if not reply.get("ok", false):
			return_to_hosts("Cannot start live view.")
			return
		offer.selected = _preference
		if _preference == "C":
			_connecting.report("Joining with live view only…")
	_offered_generation = 0
	session_ready.emit(host, offer)


func _start(host: SessionHost, offer: Dictionary) -> void:
	_anchor = offer.settingsAnchor
	_attempt = Attempt.new()
	add_child(_attempt)
	move_child(_attempt, 0)
	_attempt.closed.connect(_closed)
	_attempt.progress.connect(_connecting.report)
	_attempt.submitted.connect(_submitted)
	if host.host_shaders:
		_attempt.opening.connect(_guard.starting.bind(host.origin))
	_attempt.access_changed.connect(_panel.refresh)
	_attempt.settings_changed.connect(_panel.refresh)
	_attempt.noted.connect(_noted)
	_attempt.sound.changed.connect(_panel.refresh)
	_attempt.sound.set_volume(_hosts.settings.sound_volume)
	_attempt.sound.wish(_hosts.settings.sound and Sound.can_play())
	_attempt.seat_selected.connect(_switch_seat)
	host.static_shaders = not _hosts.settings.moving_effects
	_attempt.downgraded.connect(_downgraded)
	_attempt.prediction_disabled.connect(func(): _preference = "B")
	var active := _profile
	_profile = null
	_attempt.start(host, offer, _hosts.settings.player_name, active, _selected_seat)


func _noted() -> void:
	_warn(_attempt.transport.note)
	_panel.refresh()


func _downgraded() -> void:
	_preference = "C"
	_panel.close()
	_place_button()


func _set_moving_effects(on: bool) -> void:
	_hosts.settings.save_moving_effects(on)
	if _attempt != null:
		_attempt.host.static_shaders = not on
		if is_instance_valid(_attempt.view):
			_attempt.view.static_shaders = not on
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


func _switch_seat(id: String) -> void:
	_selected_seat = id
	_may_report = true
	_epoch += 1
	_drop_attempt()
	_connecting.present(_host_name)
	_retry(_host)


func _submitted() -> void:
	_playing = true
	_retrying = false
	_connecting.hide()
	if not OS.has_feature("mobile") and _previous_mode < 0:
		_previous_mode = get_window().mode
		get_window().mode = Window.MODE_FULLSCREEN
	DisplayServer.screen_set_keep_on(_hosts.settings.keep_screen_on)
	_place_button()
	_guard.played()
	_settling.start(ShaderGuard.SETTLE_SECONDS)


func _place_button() -> void:
	if not _playing or not _hosts.get_node("%ShowSettings").button_pressed or _panel.visible:
		_button.hide()
		return
	var area := Layout.safe_rect(_panel)
	var factor := minf(area.size.x / 440, area.size.y / 400)
	var touch: float = _button.get_theme_constant("touch", "Couch")
	_button.size = _button.get_combined_minimum_size().max(Vector2(touch * 2, touch))
	_button.scale = Vector2.ONE * factor
	var room := area.size - _button.size * factor
	var x := 0.0 if _anchor.ends_with("left") else (0.5 if _anchor.ends_with("center") else 1.0)
	_button.position = area.position + room * Vector2(x, 0 if _anchor.begins_with("top") else 1)
	_button.show()


func _change_rate(rate: int) -> void:
	_attempt.event({"type": "settings", "values": {"refreshRate": rate}})


func _toggle_panel() -> void:
	if _panel.confirmation.dismiss():
		return
	if _panel.visible:
		_panel.close()
	elif _attempt != null:
		_attempt.cancel_input()
		if _playing:
			_panel.open(_attempt)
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
	_panel.close()
	_panel.unload()
	_button.hide()
	_playing = false
	if _attempt != null:
		_attempt.queue_free()
		_attempt = null
		if is_instance_valid(_host):
			_warn(WebTransport.remembered(_host.origin))
	_settling.stop()
	_guard.settled()
	DisplayServer.screen_set_keep_on(_keep_on)


func _closed(reason: String, message: String) -> void:
	var reconnect := _previous_mode >= 0 or _playing or _suspended
	if not message.is_empty():
		return_to_hosts(message)
	elif _suspended:
		_drop_attempt()
	elif reason == "disconnected" and reconnect and not _retrying:
		_drop_attempt()
		_retrying = true
		_connecting.present(_host_name)
		_retry(_host)
	elif reason == "left":
		return_to_hosts("You left the session.")
	elif reason in ["disconnected", "invalid_control", "overflow"]:
		return_to_hosts("The session ended. Try connecting again.")
	else:
		return_to_hosts(reason)


func _retry(host: SessionHost) -> void:
	var epoch := _epoch
	await get_tree().create_timer(0.5).timeout
	if epoch == _epoch and is_instance_valid(host) and host == _host and not _suspended:
		_fetch(host)


func _input(event: InputEvent) -> void:
	# The layer choice has no script of its own.
	if _gamepad.take(%Layers, event, _leave, func() -> void: _primary.grab_focus()) or _scroll_features(event):
		return
	if not _playing or not _focused or _suspended:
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
			_gamepad.presses.clear()
			_edge_finger = -1
			_consumed.clear()
			if _attempt != null:
				_attempt.cancel_input()
		NOTIFICATION_WM_GO_BACK_REQUEST:
			# A gamepad can report its B as Back too, and one press does one thing.
			if _panel.holds_back_button() or _gamepad.holds_back_button() \
					or _connecting.gamepad.holds_back_button() or _hosts.gamepad.holds_back_button() \
					or _help.gamepad.holds_back_button():
				return
			if _help.visible:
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
			_drop_race()
			_drop_check()
			_abandon_offer()
			if _attempt != null:
				_attempt.cancel_input()
				_attempt.event({"type": "disconnect"})
				if _suspended:
					_connecting.present(_host_name)
		NOTIFICATION_APPLICATION_RESUMED:
			_background = false
			_listen()
			if _suspended:
				_suspended = false
				_fetch(_host)
		NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE:
			_fit_layers()
			_place_button()


func _exit_tree() -> void:
	_guard.settled()
	if _profile != null:
		_profile.free()
		_profile = null
