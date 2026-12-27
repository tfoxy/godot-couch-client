extends Control
## Says why a connection failed, or why it may, and what to do: one cause, one next
## step, and the evidence on request.

signal connect_requested(origin: String, host_name: String)
signal back_requested

const ScreenLayout = preload("screen_layout.gd")
const ConnectingView = preload("connecting_view.gd")
const WifiSettings = preload("../net/wifi_settings.gd")

## Every code the connection check reports. See docs/discovery.md.
const CODES: Array[String] = ["no_network", "other_network", "vpn", "nothing_there", "not_listening",
	"other_port", "blocked", "moved", "os_denied", "tls", "game_refused", "not_a_host", "name_not_found", "reachable",
	"unknown"]

const _TCP := {"ok": "The connection opened.", "refused": "The computer refused the connection.",
	"unreachable": "Nothing was reached at that address.", "net_unreachable": "No route to that network.",
	"timeout": "No reply to the connection.", "denied": "The system did not allow the connection.",
	"error": "The connection failed."}
const _ORDINALS: Array[String] = ["first", "second", "third"]
const _STILL := "Still trying to connect."
## Coming back to the app from another one raises one or more of these.
const _BACK: Array[int] = [NOTIFICATION_APPLICATION_RESUMED, NOTIFICATION_APPLICATION_FOCUS_IN,
	NOTIFICATION_WM_WINDOW_FOCUS_IN]
const _KINDS := {"wifi": "Wi-Fi", "ethernet": "cable", "mobile": "mobile data", "vpn": "VPN", "other": "other network"}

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
		"no_network": return "This device is not on Wi-Fi"
		"other_network":
			return "You're probably on a different %s than the game" \
				% ("network" if _own(_facts(of)).get("kind") == "ethernet" else "Wi-Fi")
		"vpn": return "A VPN may be in the way"
		"nothing_there": return "The game may not be at that address"
		"not_listening": return "The game is not waiting for players"
		"other_port": return "The game has a new address"
		"blocked": return "The computer may be blocking this device"
		"moved": return "The game may have moved"
		"os_denied": return "This device is blocking the app"
		"tls": return "A secure connection may not work here"
		"game_refused": return "The game did not let this device in"
		"not_a_host": return "That address is not the game"
		"name_not_found": return "That address could not be found"
		"reachable": return "The game did not reply"
	return "The game may be out of reach"


## The same cause beside an attempt that may still succeed.
static func cause(of: Dictionary) -> String:
	return ("The game has not replied yet" if of.code == "reachable" else title(of)) + "."


## What to do, first thing first. Under 30 words, and 45 for another network or a
## silent address on Windows.
static func advice(of: Dictionary) -> String:
	match str(of.code):
		"no_network":
			return "Join the same Wi-Fi as the game's computer, then try again. Mobile data won't work."
		"other_network":
			match _own(_facts(of)).get("kind"):
				"mobile":
					return "This device is using mobile data. It must use the same home Wi-Fi as the game's computer. " \
						+ "Check which Wi-Fi the computer uses, then join it here."
				"ethernet":
					return "This device and the game's computer must use the same home network. Check that both connect " \
						+ "to your home router, by cable or its Wi-Fi. Guest Wi-Fi won't work."
			return "This device and the game's computer must use the same home network. Check which Wi-Fi the " \
				+ "computer uses, then join it here. Guest Wi-Fi and mobile data won't work."
		"vpn":
			return "Turn off the VPN on this device, then try again. If you need it, let it reach devices at home."
		"nothing_there":
			return "Check that the game is open and use the address it shows now. Guest Wi-Fi can also stop devices " \
				+ "from seeing each other."
		"not_listening":
			return "Open the game on the computer and let others join, then try again. If it is open, check the " \
				+ "address it shows."
		"other_port":
			return "Use the button below to connect to the new address."
		"blocked":
			return "On the game's computer, let the game through the firewall, then try again. It may have asked " \
				+ "about this when the game started."
		"moved":
			# Without the advertised name, which can be longer than the screen.
			if of.get("moved", {}).get("otherName", false):
				return "Your saved game may be at another address. Check that it is yours, then connect."
			return "A game with the same name is at another address. Check that it is yours, then connect."
		"os_denied":
			return "Open this device's settings, let this app use your home network, then try again."
		"tls":
			return "Use the direct address the game shows. This device may not trust the address you used."
		"game_refused":
			return "Restart the game on its computer, then try again. It answered with an error."
		"not_a_host":
			return "Type the address exactly as the game shows it, including any numbers after a colon."
		"name_not_found":
			return "Check the spelling, or type the address the game shows."
		"reachable":
			return "Restart the game on the computer, then try again. The computer is there, but the game does not answer."
	var general := "Check that the game is open on the computer and both use the same Wi-Fi, then try again."
	# On Windows a firewall that drops the connection and an address without a computer
	# look the same.
	if system == "Windows" and _facts(of).get("tcp", {}).get("result") == "timeout":
		general += " If they do, the firewall on the game's computer may be blocking this device."
	return general


## This device's address and the new one of a moved game, each on a line of its own.
## "" unless both are known and the cause is about them.
static func addresses(of: Dictionary) -> String:
	var source: Variant = _facts(of).get("source")
	if of.code != "moved" or not source is String:
		return ""
	return ScreenLayout.display_text("This device: %s" % source) + "\n" \
		+ ScreenLayout.display_text("Game: %s" % _short(of.moved.origin, of.origin))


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
	# For another network, the address that is compared, which need not be the route's.
	var elsewhere: bool = of.code == "other_network"
	var device: Variant = _own(facts).get("address") if elsewhere else source
	if device is String:
		lines.append("This device: %s%s." % [device, _kind(facts, device)])
	if elsewhere:
		if source is String and source != device:
			lines.append("The route uses %s%s." % [source, _kind(facts, source)])
		if _interfaces(facts).any(func(i: Dictionary) -> bool: return i.get("kind") == "vpn"):
			lines.append("A VPN is also on.")
	var authority := str(of.origin).get_slice("://", 1)
	var host := authority.left(authority.rfind(":"))
	if for_report and not host.is_valid_ip_address() and not host.begins_with("["):
		host = str(facts.get("host", "a host name"))
	# After a move, what the probes found is about the address that was chosen.
	var old := " at the old address" if of.code == "moved" else ""
	var game := "Game%s: %s, port %d." % [old, host, _port(str(of.origin))]
	if facts.has("host") and facts.host != host:
		game += " Checked at %s." % facts.host
	lines.append(ScreenLayout.display_text(game))
	if facts.has("tcp"):
		lines.append(_TCP.get(facts.tcp.get("result"), "The connection failed."))
	if facts.has("discovery"):
		var ports: Array = facts.discovery.map(func(reply: Dictionary) -> String: return str(int(reply.port)))
		lines.append("Game search%s: " % old + ("no answer." if ports.is_empty() else "answered for port %s." % ", ".join(ports)))
	var ping: String = facts.get("ping", {}).get("result", "")
	if ping in ["answer", "no_answer"]:
		var to := " to the old address" if of.code == "moved" else ""
		lines.append("Ping%s: %s." % [to, "answered" if ping == "answer" else "no answer"])
	var error := _request(of.get("attempt", {}))
	if not error.is_empty():
		lines.append("The request: %s" % error)
	if of.code == "moved":
		var found := "A game that looks like the saved one" if of.moved.get("otherName", false) \
			else "A game with the same name"
		lines.append("%s answered at %s, port %d." \
			% [found, str(of.moved.origin).get_slice("://", 1).get_slice(":", 0), _port(of.moved.origin)])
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
static func _kind(facts: Dictionary, address: String) -> String:
	for interface: Dictionary in _interfaces(facts):
		if interface.get("address") == address:
			return " (%s)" % _KINDS.get(interface.get("kind"), "other network")
	return ""


static func _facts(of: Dictionary) -> Dictionary:
	return of.get("check", {}).get("facts", {})


static func _interfaces(facts: Dictionary) -> Array:
	var list: Variant = facts.get("interfaces")
	return list if list is Array else []


static func _port(origin: String) -> int:
	return origin.substr(origin.rfind(":") + 1).to_int()


## The address the probes used, else the one the player chose.
static func _checked(of: Dictionary) -> String:
	var authority := str(of.origin).get_slice("://", 1)
	return str(_facts(of).get("host", authority.left(authority.rfind(":"))))


## Another address as people compare it: with its port only when that changed too.
static func _short(address: String, failed: String) -> String:
	var authority := address.get_slice("://", 1)
	return authority.left(authority.rfind(":")) if _port(address) == _port(failed) else authority


static func _request(attempt: Dictionary) -> String:
	if attempt.get("error") == "refused":
		return "HTTP %d." % attempt.get("status", 0)
	if attempt.get("error") == "invalid_offer":
		return "the reply was not an offer."
	match attempt.get("result", -1):
		HTTPRequest.RESULT_TIMEOUT: return "timed out."
		HTTPRequest.RESULT_CANT_CONNECT: return "could not connect."
		HTTPRequest.RESULT_CANT_RESOLVE: return "the name was not found."
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR: return "the secure handshake failed."
		HTTPRequest.RESULT_CONNECTION_ERROR: return "the connection was lost."
		HTTPRequest.RESULT_NO_RESPONSE: return "no response."
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED: return "redirected elsewhere."
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED: return "the reply was too large."
	return "it failed." if attempt.has("error") else ""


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
		%Copy.text = "Report copied")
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
		%Copy.text = "Copy report"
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
		%Action.text = "Open Wi-Fi settings"
	elif _target() != "":
		%Action.text = "Connect to " + _short(_target(), report.origin)
	%Evidence.text = "\n".join(evidence(report))


## The part that differs is coloured and bold; a screen reader is told which it is.
func _show_comparison() -> void:
	var both := compared(report)
	%Compare.visible = not both.is_empty()
	if both.is_empty():
		return
	var part: int = both.part
	var colour := get_theme_color("warn", "Couch").to_html(false)
	for row: Array in [[%Device, "This device", both.device], [%Game, "Game", both.game]]:
		var numbers: PackedStringArray = row[2].split(".")
		if part >= 0:
			numbers[part] = "[color=#%s][b]%s[/b][/color]" % [colour, numbers[part]]
		(row[0] as RichTextLabel).text = ".".join(numbers)
		var said := "%s %s" % [row[1], row[2]]
		if part >= 0:
			said += ". The %s number differs." % _ORDINALS[part]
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
	%Copy.text = "Copy report"
	%Details.text = "Hide details" if open else "Details"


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
