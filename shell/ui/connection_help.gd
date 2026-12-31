extends Control
## Says why a connection failed, or why it may, and what to do: one cause, one next
## step, and the evidence on request.

const Texts = preload("res://shell/ui/texts.gd")

signal connect_requested(origin: String, host_name: String)
signal back_requested

const HostOrigin = preload("../net/host_origin.gd")
const ScreenLayout = preload("screen_layout.gd")
const ConnectingView = preload("connecting_view.gd")
const WifiSettings = preload("../net/wifi_settings.gd")

## Every code the connection check reports. See docs/discovery.md.
const CODES: Array[String] = ["no_network", "other_network", "vpn", "nothing_there", "not_listening",
	"other_port", "blocked", "moved", "os_denied", "tls", "game_refused", "not_a_host", "name_not_found", "reachable",
	"unknown"]

static var _STILL := Texts.t("help.still_trying_to_connect")
## Coming back to the app from another one raises one or more of these.
const _BACK: Array[int] = [NOTIFICATION_APPLICATION_RESUMED, NOTIFICATION_APPLICATION_FOCUS_IN,
	NOTIFICATION_WM_WINDOW_FOCUS_IN]


## A stick or trigger counts as tilted from the first and as centred below the second,
## as for the session panel.
const _TILTED := 0.5
const _CENTRED := 0.35

## The system this runs on. Tests stand in for another one.
static var system := OS.get_name()

var gamepad := ConnectingView.Gamepad.new()
# Sticks and triggers tilted, and keys pressed, on this view. See _begun_here.
var _tilted := {}
var _keys := ConnectingView.Prompt.Presses.new()
# Presses that only brought the focused button into view.
var _revealing := ConnectingView.Prompt.Presses.new()
var report := {}
## Tests stand in for the clipboard, which a headless display does not have.
var copy_text := func(text: String) -> void: DisplayServer.clipboard_set(text)
## Tests stand in for the system page.
var wifi := WifiSettings.new()

var _host_name: String
## Set while the main button opens the Wi-Fi page, and then while the player is there.
var _offers_wifi := false
var _went_to_wifi := false

@onready var _area: Control = $SafeArea
@onready var _scroll: ScrollContainer = %Scroll
@onready var _column: VBoxContainer = %Column


## The one-line cause.
static func title(of: Dictionary) -> String:
	match str(of.code):
		"no_network": return Texts.t("help.this_device_is_not_on_wi_fi")
		"other_network":
			return Texts.t("help.other_network_wired") if _own(_facts(of)).get("kind") == "ethernet" else Texts.t("help.other_network")
		"vpn": return Texts.t("help.a_vpn_may_be_in_the_way")
		"nothing_there": return Texts.t("help.the_game_may_not_be_at_that")
		"not_listening": return Texts.t("help.the_game_is_not_waiting_for_players")
		"other_port": return Texts.t("help.the_game_has_a_new_address")
		"blocked": return Texts.t("help.the_computer_may_be_blocking_this_device")
		"moved": return Texts.t("help.the_game_may_have_moved")
		"os_denied": return Texts.t("help.this_device_is_blocking_the_app")
		"tls": return Texts.t("help.a_secure_connection_may_not_work_here")
		"game_refused": return Texts.t("help.the_game_did_not_let_this_device")
		"not_a_host": return Texts.t("help.that_address_is_not_the_game")
		"name_not_found": return Texts.t("help.that_address_could_not_be_found")
		"reachable": return Texts.t("help.the_game_did_not_reply")
	return Texts.t("help.out_of_reach")


## The same cause beside an attempt that may still succeed.
static func cause(of: Dictionary) -> String:
	return Texts.t("help.the_game_has_not_replied_yet") if of.code == "reachable" else title(of)


## What to do, first thing first. Under 30 words, and 45 for another network or a
## silent address on Windows.
static func advice(of: Dictionary) -> String:
	match str(of.code):
		"no_network":
			return Texts.t("help.join_the_same_wi_fi_as_the")
		"other_network":
			match _own(_facts(of)).get("kind"):
				"mobile":
					return Texts.t("help.this_device_is_using_mobile_data_it")
				"ethernet":
					return Texts.t("help.other_network_wired_advice")
			return Texts.t("help.other_network_advice")
		"vpn":
			return Texts.t("help.turn_off_the_vpn_on_this_device")
		"nothing_there":
			return Texts.t("help.check_that_the_game_is_open_and")
		"not_listening":
			return Texts.t("help.open_the_game_on_the_computer_and")
		"other_port":
			return Texts.t("help.use_the_button_below_to_connect_to")
		"blocked":
			return Texts.t("help.on_the_game_s_computer_let_the")
		"moved":
			# Without the advertised name, which can be longer than the screen.
			if of.get("moved", {}).get("otherName", false):
				return Texts.t("help.your_saved_game_may_be_at_another")
			return Texts.t("help.a_game_with_the_same_name_is")
		"os_denied":
			return Texts.t("help.open_this_device_s_settings_let_this")
		"tls":
			return Texts.t("help.use_the_direct_address_the_game_shows")
		"game_refused":
			return Texts.t("help.restart_the_game_on_its_computer_then")
		"not_a_host":
			return Texts.t("help.type_the_address_exactly_as_the_game")
		"name_not_found":
			return Texts.t("help.check_the_spelling_or_type_the_address")
		"reachable":
			return Texts.t("help.restart_the_game_on_the_computer_then")
	# Tailscale and other VPNs hand out these addresses, and the game need not be on this Wi-Fi.
	if HostOrigin.vpn_address(_checked(of)):
		return Texts.t("help.game_open")
	var general := Texts.t("help.check_that_the_game_is_open_on")
	# On Windows a firewall that drops the connection and an address without a computer
	# look the same.
	if system == "Windows" and _facts(of).get("tcp", {}).get("result") == "timeout":
		general += Texts.t("help.if_they_do_the_firewall_on_the")
	return general


## This device's address and the new one of a moved game, each on a line of its own.
## "" unless both are known and the cause is about them.
static func addresses(of: Dictionary) -> String:
	var source: Variant = _facts(of).get("source")
	if of.code != "moved" or not source is String:
		return ""
	return ScreenLayout.display_text(Texts.t("help.device_address", {"address": source})) + "\n" \
		+ ScreenLayout.display_text(Texts.t("help.game_address", {"address": _short(of.moved.origin, of.origin)}))


## For another network, the two addresses to compare: `{device, game, part}`, where
## `part` is the first of the leading three numbers that differs, or -1. Empty for
## other causes and unless both are known.
static func compared(of: Dictionary) -> Dictionary:
	if of.code != "other_network":
		return {}
	var device := str(_own(_facts(of)).get("address", ""))
	var game := _checked(of)
	if not device.is_valid_ip_address() or not game.is_valid_ip_address() or game.contains(":"):
		return {}
	var mine := device.split(".")
	var theirs := game.split(".")
	var part := -1
	for i: int in 3:
		if mine[i] != theirs[i]:
			part = i
			break
	return {"device": device, "game": game, "part": part}


## The interface to compare with the game's address: the one the route uses, unless
## that is a VPN, whose address says nothing about the network this device is on.
static func _own(facts: Dictionary) -> Dictionary:
	var source: Variant = facts.get("source")
	var list := _interfaces(facts)
	var routed := {"address": source} if source is String else {}
	for interface: Dictionary in list:
		if interface.get("address") == source:
			routed = interface
	if not routed.is_empty() and routed.get("kind") != "vpn":
		return routed
	for kind: String in ["wifi", "ethernet", "mobile"]:
		for interface: Dictionary in list:
			if interface.get("kind") == kind:
				return interface
	return routed


## The evidence in plain words. For the report, which holds no host name, a named
## host shows as the address that was checked.
static func evidence(of: Dictionary, for_report := false) -> PackedStringArray:
	var facts := _facts(of)
	var lines := PackedStringArray()
	var source: Variant = facts.get("source")
	var elsewhere: bool = of.code == "other_network"
	var device: Variant = _own(facts).get("address") if elsewhere else source
	if device is String:
		lines.append(Texts.t("help.evidence_device", {"address": device, "kind": _kind(facts, device, for_report)}, for_report))
	if elsewhere:
		if source is String and source != device:
			lines.append(Texts.t("help.evidence_route", {"address": source, "kind": _kind(facts, source, for_report)}, for_report))
		if _interfaces(facts).any(func(i: Dictionary) -> bool: return i.get("kind") == "vpn"):
			lines.append(Texts.t("help.evidence_vpn", {}, for_report))
	var authority := str(of.origin).get_slice("://", 1)
	var host := authority.left(authority.rfind(":"))
	if for_report and not host.is_valid_ip_address() and not host.begins_with("["):
		host = str(facts.get("host", Texts.t("help.evidence_host_name", {}, true)))
	var old: bool = of.code == "moved"
	var args := {"host": host, "port": _port(str(of.origin))}
	var game := Texts.t("help.evidence_game_old", args, for_report) if old else Texts.t("help.evidence_game", args, for_report)
	if facts.has("host") and facts.host != host:
		game += Texts.t("help.evidence_checked", {"host": facts.host}, for_report)
	lines.append(ScreenLayout.display_text(game))
	if facts.has("tcp"):
		lines.append(_tcp(facts.tcp.get("result", ""), for_report))
	if facts.has("discovery"):
		var ports: Array = facts.discovery.map(func(reply: Dictionary) -> String: return str(int(reply.port)))
		var listed := ""
		for port: String in ports:
			listed = port if listed.is_empty() else Texts.t("accessibility.list", {"first": listed, "second": port}, for_report)
		var port_args := {"ports": listed}
		if ports.is_empty():
			lines.append(Texts.t("help.search_empty_old", {}, for_report) if old else Texts.t("help.search_empty", {}, for_report))
		else:
			lines.append(Texts.t("help.search_ports_old", port_args, for_report) if old else Texts.t("help.search_ports", port_args, for_report))
	var ping: String = facts.get("ping", {}).get("result", "")
	if ping == "answer":
		lines.append(Texts.t("help.ping_answer_old", {}, for_report) if old else Texts.t("help.ping_answer", {}, for_report))
	elif ping == "no_answer":
		lines.append(Texts.t("help.ping_no_answer_old", {}, for_report) if old else Texts.t("help.ping_no_answer", {}, for_report))
	var error := _request(of.get("attempt", {}), for_report)
	if not error.is_empty():
		lines.append(Texts.t("help.request", {"error": error}, for_report))
	if old:
		var moved := {"host": str(of.moved.origin).get_slice("://", 1).get_slice(":", 0), "port": _port(of.moved.origin)}
		lines.append(Texts.t("help.moved_other", moved, for_report) if of.moved.get("otherName", false) else Texts.t("help.moved_same", moved, for_report))
	return lines


## Plain text for the player to copy. It holds no player, host or network name and no
## file path, so the host's advertised names and interface names are left out.
static func report_text(of: Dictionary, at := Time.get_datetime_string_from_system(true, true)) -> String:
	var facts := _facts(of)
	var lines := PackedStringArray([
		"Couch Client %s" % ProjectSettings.get_setting("application/config/version", ""),
		"%s %s" % [OS.get_name(), OS.get_version()],
		"%s UTC" % at,
		"Verdict: %s (%s)" % [of.code, "certain" if of.certain else "not certain"]])
	lines.append_array(evidence(of, true))
	if facts.has("tcp"):
		lines.append("TCP: %s after %d ms. On the local link: %s." % [facts.tcp.get("result"),
			facts.tcp.get("ms", 0), {true: "yes", false: "no"}.get(facts.get("onLink"), "unknown")])
	for interface: Dictionary in _interfaces(facts):
		lines.append("Interface: %s/%d %s" % [interface.get("address"), interface.get("prefix", 0), interface.get("kind")])
	var attempt: Dictionary = of.get("attempt", {})
	lines.append("Attempt: error=%s result=%s status=%s" % [attempt.get("error", "-"),
		attempt.get("result", "-"), attempt.get("status", "-")])
	return "\n".join(lines) + "\n"


## The kind of the interface with this address, in brackets, or "" for none.
static func _kind(facts: Dictionary, address: String, for_report: bool) -> String:
	for interface: Dictionary in _interfaces(facts):
		if interface.get("address") == address:
			var kind := _kind_name(interface.get("kind", ""), for_report)
			return Texts.t("help.kind", {"kind": kind}, for_report)
	return ""


static func _kind_name(code: String, for_report: bool) -> String:
	match code:
		"wifi": return Texts.t("help.kind.wi_fi", {}, for_report)
		"ethernet": return Texts.t("help.kind.cable", {}, for_report)
		"mobile": return Texts.t("help.kind.mobile_data", {}, for_report)
		"vpn": return Texts.t("help.kind.vpn", {}, for_report)
	return Texts.t("help.kind.other_network", {}, for_report)


static func _tcp(code: String, for_report: bool) -> String:
	match code:
		"ok": return Texts.t("help.the_connection_opened", {}, for_report)
		"refused": return Texts.t("help.the_computer_refused_the_connection", {}, for_report)
		"unreachable": return Texts.t("help.nothing_was_reached_at_that_address", {}, for_report)
		"net_unreachable": return Texts.t("help.no_route_to_that_network", {}, for_report)
		"timeout": return Texts.t("help.no_reply_to_the_connection", {}, for_report)
		"denied": return Texts.t("help.the_system_did_not_allow_the_connection", {}, for_report)
	return Texts.t("help.the_connection_failed", {}, for_report)


static func _facts(of: Dictionary) -> Dictionary:
	return of.get("check", {}).get("facts", {})


static func _interfaces(facts: Dictionary) -> Array:
	var list: Variant = facts.get("interfaces")
	return list if list is Array else []


static func _port(origin: String) -> int:
	return origin.substr(origin.rfind(":") + 1).to_int()


## The address the probes used, else the one the player chose.
static func _checked(of: Dictionary) -> String:
	var authority := str(of.get("origin", "")).get_slice("://", 1)
	return str(_facts(of).get("host", authority.left(authority.rfind(":"))))


## Another address as people compare it: with its port only when that changed too.
static func _short(address: String, failed: String) -> String:
	var authority := address.get_slice("://", 1)
	return authority.left(authority.rfind(":")) if _port(address) == _port(failed) else authority


static func _request(attempt: Dictionary, for_report: bool) -> String:
	if attempt.get("error") == "refused":
		return Texts.t("help.http", {"status": attempt.get("status", 0)}, for_report)
	if attempt.get("error") == "invalid_offer":
		return Texts.t("help.the_reply_was_not_an_offer", {}, for_report)
	match attempt.get("result", -1):
		HTTPRequest.RESULT_TIMEOUT: return Texts.t("help.timed_out", {}, for_report)
		HTTPRequest.RESULT_CANT_CONNECT: return Texts.t("help.could_not_connect", {}, for_report)
		HTTPRequest.RESULT_CANT_RESOLVE: return Texts.t("help.the_name_was_not_found", {}, for_report)
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR: return Texts.t("help.the_secure_handshake_failed", {}, for_report)
		HTTPRequest.RESULT_CONNECTION_ERROR: return Texts.t("help.the_connection_was_lost", {}, for_report)
		HTTPRequest.RESULT_NO_RESPONSE: return Texts.t("help.no_response", {}, for_report)
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED: return Texts.t("help.redirected_elsewhere", {}, for_report)
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED: return Texts.t("help.the_reply_was_too_large", {}, for_report)
	return Texts.t("help.it_failed", {}, for_report) if attempt.has("error") else ""


func _ready() -> void:
	$Background.color = get_theme_color("ground", "Couch")
	for margin: String in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		%Margin.add_theme_constant_override(margin, _size("space_4"))
	%Rows.add_theme_constant_override("h_separation", _size("space_4"))
	for address: RichTextLabel in [%Device, %Game]:
		address.add_theme_color_override("default_color", get_theme_color("text", "Couch"))
	for button: Button in [%Action, %Retry, %Back, %Details, %Copy]:
		button.custom_minimum_size.y = _size("touch")
	%Action.pressed.connect(_act)
	%Retry.pressed.connect(func() -> void: connect_requested.emit(report.origin, _host_name))
	%Back.pressed.connect(func() -> void: back_requested.emit())
	%Details.pressed.connect(func() -> void: _open_details(not %Evidence.visible))
	%Copy.pressed.connect(func() -> void:
		copy_text.call(report_text(report))
		%Copy.text = Texts.t("hosts.report_copied"))
	resized.connect(_fit)


## `running` says that the attempt is still going on behind the view.
func present(result: Dictionary, host_name: String, running := false) -> void:
	_host_name = host_name
	_went_to_wifi = false
	# A press begun on what was shown before must not answer this.
	_drop_presses()
	_write(result)
	%Still.text = _STILL if running else ""
	%Still.visible = running
	# The line takes what a sideways phone has to spare, so the rows stand closer. A later
	# word on the same cause leaves them there.
	_column.add_theme_constant_override("separation", _size("space_2" if running else "space_3"))
	_open_details(false)
	_scroll.scroll_vertical = 0
	show()
	_fit()
	_default_focus().grab_focus()


## A later word on the attempt behind the view. With the same cause the view stays as
## the player left it; another cause is presented anew.
func revise(result: Dictionary, running := false) -> void:
	if result.code != report.code:
		present(result, _host_name, running)
		return
	# With no time in either, only what has happened since tells the reports apart.
	var changed := report_text(result, "") != report_text(report, "")
	_write(result)
	if changed:
		# What was copied is no longer the report.
		%Copy.text = Texts.t("common.copy_report")
	# The line keeps its room, so that no button moves under a finger.
	%Still.text = _STILL if running else ""


## Closes for what follows: nothing held down here acts on a button once it is gone.
func dismiss() -> void:
	_drop_presses()
	hide()


func _drop_presses() -> void:
	# Hiding a button under a held mouse button or finger releases it, which would press it.
	for button: Button in [%Action, %Retry, %Back, %Details, %Copy]:
		button.disabled = true
		button.disabled = false


func _write(result: Dictionary) -> void:
	report = result
	%Title.text = title(report)
	%Advice.text = advice(report)
	%Addresses.text = addresses(report)
	%Addresses.visible = not %Addresses.text.is_empty()
	_show_comparison()
	_offers_wifi = report.code == "other_network" and wifi.can_open()
	%Action.visible = _offers_wifi or _target() != ""
	if _offers_wifi:
		%Action.text = Texts.t("help.open_wi_fi_settings")
	elif _target() != "":
		%Action.text = Texts.t("help.connect_to", {"address": _short(_target(), report.origin)})
	%Evidence.text = "\n".join(evidence(report))


## The part that differs is coloured and bold; a screen reader is told which it is.
func _show_comparison() -> void:
	var both := compared(report)
	%Compare.visible = not both.is_empty()
	if both.is_empty():
		return
	var part: int = both.part
	var colour := get_theme_color("warn", "Couch").to_html(false)
	for row: Array in [[%Device, Texts.t("common.device"), both.device], [%Game, Texts.t("common.game"), both.game]]:
		var numbers: PackedStringArray = row[2].split(".")
		if part >= 0:
			numbers[part] = "[color=#%s][b]%s[/b][/color]" % [colour, numbers[part]]
		(row[0] as RichTextLabel).text = ".".join(numbers)
		var said := Texts.t("accessibility.words", {"first": row[1], "second": row[2]})
		if part >= 0:
			said += [Texts.t("help.first_differs"), Texts.t("help.second_differs"), Texts.t("help.third_differs")][part]
		(row[0] as RichTextLabel).accessibility_name = said
	%Same.visible = part >= 0


## The address the specific action connects to, or "". It never changes the scheme.
func _target() -> String:
	if report.get("code") == "moved":
		return report.moved.origin
	if not report.has("port"):
		return ""
	var origin: String = report.origin
	return origin.left(origin.rfind(":") + 1) + str(report.port)


func _act() -> void:
	if _offers_wifi:
		_went_to_wifi = true
		wifi.open()
		return
	# A host entered by hand is named by its address, which this one replaces.
	connect_requested.emit(_target(), _target() if _host_name == report.origin else _host_name)


func _default_focus() -> Button:
	return %Action if %Action.visible else %Retry


func _open_details(open: bool) -> void:
	%Evidence.visible = open
	%Copy.visible = open
	%Copy.text = Texts.t("common.copy_report")
	%Details.text = Texts.t("help.hide_details") if open else Texts.t("connection.details")


func _fit() -> void:
	if not is_visible_in_tree():
		return
	ScreenLayout.fit_phone(self, _area)
	# A wide window is short: one row for both leaves more lines to the details.
	%Pair.vertical = _area.size.x <= _area.size.y
	# Stacked, the two are spaced as the other buttons are.
	%Pair.add_theme_constant_override("separation",
		_column.get_theme_constant("separation") if %Pair.vertical else _size("space_3"))
	_column.custom_minimum_size.x = minf(_size("panel"), _area.size.x - _size("space_4") * 2)


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


func _notification(what: int) -> void:
	if what in ConnectingView.Prompt.AWAY:
		gamepad.presses.clear()
		_revealing.clear()
		_keys.clear()
		_tilted.clear()
	elif _went_to_wifi and what in _BACK:
		# Back from the Wi-Fi page. A running attempt starts again by itself; after one
		# that ended, trying again is the player's to do.
		_went_to_wifi = false
		if is_visible_in_tree():
			%Retry.grab_focus()
	elif is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func _input(event: InputEvent) -> void:
	# Hidden too: nothing begun or used here must reach what follows.
	if _begun_here(event):
		return
	if _revealing.released(self, event, false) or _reveal(event):
		return
	if gamepad.take(self, event, back_requested.emit, func() -> void: _default_focus().grab_focus()) \
			or not is_visible_in_tree():
		return
	if event is InputEventKey and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		back_requested.emit()
	else:
		_scroll_past(event)


## A tilt or a key begun on the view is the view's until it is let go. It works as usual
## while the view is shown; after that the rest of it is used up here, and true.
func _begun_here(event: InputEvent) -> bool:
	var listening := is_visible_in_tree()
	if event is InputEventKey:
		if not listening:
			return _keys.released(self, event, false)
		if event.is_pressed() and not event.is_echo():
			_keys.note(event)
	elif event is InputEventJoypadMotion:
		var motion := event as InputEventJoypadMotion
		var id := "%d/%d" % [motion.device, motion.axis]
		var held := _tilted.has(id)
		if absf(motion.axis_value) < _CENTRED:
			_tilted.erase(id)
		elif listening and absf(motion.axis_value) >= _TILTED:
			_tilted[id] = true
		if held and not listening:
			get_viewport().set_input_as_handled()
			return true
	return false


## A or Enter on a button out of view only brings it back, so that nothing is done
## unseen. The next press acts.
func _reveal(event: InputEvent) -> bool:
	var focused: Control = get_viewport().gui_get_focus_owner()
	if not is_visible_in_tree() or not ConnectingView.Prompt.is_accept(event) \
			or focused == null or not _scroll.is_ancestor_of(focused) \
			or _scroll.get_global_rect().grow(_area.scale.y + 1).encloses(focused.get_global_rect()):
		return false
	var before := _scroll.scroll_vertical
	_scroll.ensure_control_visible(focused)
	# A button taller than the view is as far in as it gets.
	if _scroll.scroll_vertical == before:
		return false
	_revealing.use(self, event)
	return true


## Text above the first button and below the last is read by moving on past them.
func _scroll_past(event: InputEvent) -> void:
	var focused: Control = get_viewport().gui_get_focus_owner()
	var bar := _scroll.get_v_scroll_bar()
	var up: bool = focused == _default_focus() and event.is_action_pressed(&"ui_up", true) and bar.value > 0
	var down: bool = focused == (%Copy if %Copy.visible else %Details) \
		and event.is_action_pressed(&"ui_down", true) and bar.value < bar.max_value - bar.page
	if not up and not down:
		return
	# A tilted stick reports again and again, and scrolls once for each tilt.
	var move: StringName = &"ui_up" if up else &"ui_down"
	if not event is InputEventJoypadMotion or Input.is_action_just_pressed_by_event(move, event):
		_scroll.scroll_vertical += _size("row") * (-1 if up else 1)
	get_viewport().set_input_as_handled()


func _enter_tree() -> void:
	Texts.localize_scene(self)
