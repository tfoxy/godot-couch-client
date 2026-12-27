extends RefCounted
## Tells an announced host that a connection to it failed: three messages, 1 s apart, each
## from the socket that heard it, so from the listening port. Its owner ticks it. See
## docs/discovery.md.

const HostMessages = preload("host_messages.gd")
const Announcements = preload("announcements.gd")
const COUNT := 3
const INTERVAL_MS := 1000

## The address and port that took no connection.
var address: String
var port: int
## The origin of the attempt that failed.
var origin: String

var _announcements: Announcements
var _code: String
var _left := COUNT
var _due_ms := 0
var _sender: PacketPeerUDP
var _id: String


func _init(announcements: Announcements, failed_address: String, failed_port: int, code: String,
		attempted: String) -> void:
	_announcements = announcements
	address = failed_address
	port = failed_port
	_code = code
	origin = attempted


## Sends the message that is due. False once there is nothing left to send, which is at once
## when no announcement of the host is held.
func tick(now_ms: int) -> bool:
	if _left > 0 and now_ms >= _due_ms:
		_follow()
		if _sender == null:
			_left = 0
		else:
			_sender.put_packet(HostMessages.encode_trouble(_id, port, _code))
			_left -= 1
			_due_ms = now_ms + INTERVAL_MS
	if _left == 0:
		stop()
	return _left > 0


## Sends nothing more, and lets the sender go.
func stop() -> void:
	_left = 0
	if _sender != null:
		_announcements.release(_sender)
		_sender = null


## Takes the sender and identifier of the host's last announcement, while there is one. After
## that the ones taken before serve.
func _follow() -> void:
	var latest := _announcements.hold(address, port)
	if latest.is_empty():
		return
	if _sender != null:
		_announcements.release(_sender)
	_sender = latest.sender
	_id = latest.id
