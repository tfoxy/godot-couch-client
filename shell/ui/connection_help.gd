extends Control
## Says why a connection failed and what to do: one cause, one next step, and the
## evidence on request.

signal connect_requested(origin: String, host_name: String)
signal back_requested

const ScreenLayout = preload("screen_layout.gd")
const ConnectingView = preload("connecting_view.gd")

## Every code the connection check reports. See docs/discovery.md.
const CODES: Array[String] = ["no_network", "other_network", "vpn", "nothing_there", "not_listening",
	"other_port", "blocked", "moved", "os_denied", "tls", "game_refused", "not_a_host", "name_not_found", "reachable",
	"unknown"]

const _TCP := {"ok": "The connection opened.", "refused": "The computer refused the connection.",
	"unreachable": "Nothing was reached at that address.", "net_unreachable": "No route to that network.",
	"timeout": "No reply to the connection.", "denied": "The system did not allow the connection.",
	"error": "The connection failed."}
const _KINDS := {"wifi": "Wi-Fi", "ethernet": "cable", "mobile": "mobile data", "vpn": "VPN", "other": "other network"}

var gamepad := ConnectingView.Gamepad.new()
# Presses that only brought the focused button into view.
var _revealing := ConnectingView.Prompt.Presses.new()
var report := {}
## Tests stand in for the clipboard, which a headless display does not have.
var copy_text := func(text: String) -> void: DisplayServer.clipboard_set(text)

var _host_name: String

@onready var _area: Control = $SafeArea
@onready var _scroll: ScrollContainer = %Scroll
@onready var _column: VBoxContainer = %Column


## The one-line cause.
static func title(of: Dictionary) -> String:
	match str(of.code):
		"no_network": return "No local network"
		"other_network": return "This device may be on another network"
		"vpn": return "A VPN may be in the way"
		"nothing_there": return "Nothing may be at that address"
		"not_listening": return "No game is waiting there"
		"other_port": return "The game is on another port"
		"blocked": return "Something may be blocking the connection"
		"moved": return "The game may have moved"
		"os_denied": return "This device blocks the local network"
		"tls": return "A secure connection may not be possible"
		"game_refused": return "The game did not let this device in"
		"not_a_host": return "Something else answers there"
		"name_not_found": return "The name was not found"
		"reachable": return "The game did not reply"
	return "The game may be out of reach"


## The same cause beside an attempt that may still succeed.
static func cause(of: Dictionary) -> String:
	return ("The game has not replied yet" if of.code == "reachable" else title(of)) + "."


## What to do, in under 30 words.
static func advice(of: Dictionary) -> String:
	match str(of.code):
		"no_network":
			return "Connect this device to the same Wi-Fi as the game, then try again."
		"other_network":
			return "Join the same Wi-Fi as the game."
		"vpn":
			return "Turn the VPN off, or allow local network access in it, then try again."
		"nothing_there":
			return "The game's address may have changed, or this Wi-Fi may keep devices apart. Check the address the game shows."
		"not_listening":
			return "The computer answers, but nothing waits on port %d. Start the game and its hosting, then try again." \
				% _port(str(of.origin))
		"other_port":
			return "The computer answers, and the game is now on port %d." % of.get("port", 0)
		"blocked":
			return "Most often it is the firewall on the game's computer. Allow the game through it, then try again."
		"moved":
			# Without the advertised name, which can be longer than the screen.
			return "A game with the same name answered at this address. Check that it is yours before you connect."
		"os_denied":
			return "Allow this app to use the local network in the device settings, then try again."
		"tls":
			return "The certificate may not be trusted on this device. Use the direct address the game shows."
		"game_refused":
			return "The game answered with an error. Restart its hosting, then try again."
		"not_a_host":
			return "That address does not answer like a game. Check the address and port the game shows."
		"name_not_found":
			return "Check the spelling, or use the address the game shows."
		"reachable":
			return "The computer answers, but the game did not. Restart its hosting, then try again."
	var error := _request(of.get("attempt", {}))
	return "Check that the game runs, both devices share one Wi-Fi, and its computer's firewall allows it." \
		+ ("" if error.is_empty() else " The request: " + error)


## This device's address and the game's, each on a line of its own so that they can
## be compared. "" unless both are known and the cause is about them.
static func addresses(of: Dictionary) -> String:
	var source: Variant = _facts(of).get("source")
	if of.code not in ["other_network", "moved"] or not source is String:
		return ""
	var game := _short(of.moved.origin, of.origin) if of.code == "moved" else _checked(of)
	return ScreenLayout.display_text("This device: %s" % source) + "\n" + ScreenLayout.display_text("Game: %s" % game)


## The evidence in plain words. For the report, which holds no host name, a named
## host shows as the address that was checked.
static func evidence(of: Dictionary, for_report := false) -> PackedStringArray:
	var facts := _facts(of)
	var lines := PackedStringArray()
	var source: Variant = facts.get("source")
	if source is String:
		var kind := ""
		for interface: Dictionary in _interfaces(facts):
			if interface.get("address") == source:
				kind = " (%s)" % _KINDS.get(interface.get("kind"), "other network")
		lines.append("This device: %s%s." % [source, kind])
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
		lines.append("A game with the same name answered at %s, port %d." \
			% [str(of.moved.origin).get_slice("://", 1).get_slice(":", 0), _port(of.moved.origin)])
	return lines


## Plain text for the player to copy. It holds no player, host or network name and no
## file path, so the host's advertised names and interface names are left out.
static func report_text(of: Dictionary) -> String:
	var facts := _facts(of)
	var lines := PackedStringArray([
		"Couch Client %s" % ProjectSettings.get_setting("application/config/version", ""),
		"%s %s" % [OS.get_name(), OS.get_version()],
		"%s UTC" % Time.get_datetime_string_from_system(true, true),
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
	_column.add_theme_constant_override("separation", _size("space_3"))
	%Pair.add_theme_constant_override("separation", _size("space_3"))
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


func present(result: Dictionary, host_name: String) -> void:
	report = result
	_host_name = host_name
	%Title.text = title(report)
	%Advice.text = advice(report)
	%Addresses.text = addresses(report)
	%Addresses.visible = not %Addresses.text.is_empty()
	%Action.visible = _target() != ""
	if report.code == "moved":
		%Action.text = "Connect to " + _short(report.moved.origin, report.origin)
	elif report.has("port"):
		%Action.text = "Use port %d" % report.port
	%Evidence.text = "\n".join(evidence(report))
	_open_details(false)
	_scroll.scroll_vertical = 0
	show()
	_fit()
	_default_focus().grab_focus()


## The address the specific action connects to, or "". It never changes the scheme.
func _target() -> String:
	if report.get("code") == "moved":
		return report.moved.origin
	if not report.has("port"):
		return ""
	var origin: String = report.origin
	return origin.left(origin.rfind(":") + 1) + str(report.port)


func _act() -> void:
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
	_column.custom_minimum_size.x = minf(_size("panel_min"), _area.size.x - _size("space_4") * 2)


func _size(value: String) -> int:
	return get_theme_constant(value, "Couch")


func _notification(what: int) -> void:
	if what in ConnectingView.Prompt.AWAY:
		gamepad.presses.clear()
		_revealing.clear()
	elif is_node_ready() and what in [NOTIFICATION_WM_POSITION_CHANGED, NOTIFICATION_WM_DPI_CHANGE]:
		_fit()


func _input(event: InputEvent) -> void:
	# Hidden too: the release of a press used here must not reach what follows.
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
