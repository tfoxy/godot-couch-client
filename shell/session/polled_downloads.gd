extends Node
## The network work of the way back. An HTTPRequest takes at least a frame for each step of a
## request: connect, send, wait, body, done. Here each HTTPClient, and whatever else `hurry`
## is given, is polled several times in a frame, for at most BUDGET_USEC of it for all of
## them together. A threaded HTTPRequest would block in reads that cancelling waits for on the
## main thread.
##
## A request ends as an HTTPRequest with these settings ends: no redirect, no compression, the
## same results, codes and limits, and the engine's TLS trust. Like an HTTPRequest it is a child
## node, so freeing the host drops it.

const BUDGET_USEC := 8000
const PAUSE_USEC := 200
const TIMEOUT_MS := 15000

## Off, each request is polled once a frame.
var eager := false
var _others: Array[Callable] = []


func _init() -> void:
	# After the nodes that start a download, so that it starts in the same frame.
	process_priority = 100


## Polls another connection with the requests, until `poll` returns true or its owner is gone.
func hurry(poll: Callable) -> void:
	_others.append(poll)


func _process(_delta: float) -> void:
	var end := Time.get_ticks_usec() + BUDGET_USEC
	while true:
		for request: Request in get_children():
			if not request.done:
				request.step()
		# A finished request may have started the next one, or given something to hurry.
		for poll: Callable in _others.duplicate():
			if not poll.is_valid() or poll.call():
				_others.erase(poll)
		var waiting := not _others.is_empty() \
				or get_children().any(func(request: Request) -> bool: return not request.done)
		if not eager or not waiting or Time.get_ticks_usec() >= end:
			return
		OS.delay_usec(PAUSE_USEC)


class Request extends Node:
	signal request_completed(result: int, code: int, headers: PackedStringArray, body: PackedByteArray)

	## Clients dropped while their name was looked up. Each keeps its lookup's slot until the
	## lookup has ended: closed at once, the slot could go to another name, which would then
	## get this lookup's address.
	static var _abandoned: Array[HTTPClient] = []

	var done := false
	var _client := HTTPClient.new()
	var _path := ""
	var _headers := PackedStringArray()
	var _limit := 0
	var _deadline := 0
	var _sent := false
	var _answered := false
	var _code := 0
	var _reply_headers := PackedStringArray()
	var _length := -1
	var _body := PackedByteArray()

	## `url` is a session origin, which always names its port, and a path.
	func request(url: String, headers: PackedStringArray, limit: int) -> Error:
		var rest := url.get_slice("://", 1)
		var authority := rest.left(rest.find("/"))
		var colon := authority.rfind(":")
		_path = rest.substr(authority.length())
		_headers = headers
		_limit = limit
		_deadline = Time.get_ticks_msec() + TIMEOUT_MS
		_release_abandoned()
		# In lowercase as an HTTPRequest sends it, which also finds its lookup in the cache.
		return _client.connect_to_host(authority.left(colon).trim_prefix("[").trim_suffix("]").to_lower(),
				authority.substr(colon + 1).to_int(), TLSOptions.client() if url.begins_with("https://") else null)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_EXIT_TREE and not done:
			done = true
			_let_go()

	## Closes the client, which only gives a lookup's slot back if the lookup has ended.
	func _let_go() -> void:
		if _client.get_status() == HTTPClient.STATUS_RESOLVING:
			_abandoned.append(_client)
		else:
			_client.close()

	static func _release_abandoned() -> void:
		for client: HTTPClient in _abandoned.duplicate():
			client.poll()
			if client.get_status() != HTTPClient.STATUS_RESOLVING:
				client.close()
				_abandoned.erase(client)

	func step() -> void:
		if Time.get_ticks_msec() >= _deadline:
			_finish(HTTPRequest.RESULT_TIMEOUT)
			return
		match _client.get_status():
			HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_REQUESTING:
				_client.poll()
			HTTPClient.STATUS_CANT_RESOLVE:
				_finish(HTTPRequest.RESULT_CANT_RESOLVE)
			HTTPClient.STATUS_CANT_CONNECT, HTTPClient.STATUS_DISCONNECTED:
				_finish(HTTPRequest.RESULT_CANT_CONNECT)
			HTTPClient.STATUS_CONNECTION_ERROR:
				_finish(HTTPRequest.RESULT_CONNECTION_ERROR)
			HTTPClient.STATUS_TLS_HANDSHAKE_ERROR:
				_finish(HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR)
			HTTPClient.STATUS_CONNECTED:
				_connected()
			HTTPClient.STATUS_BODY:
				_read_body()

	func _connected() -> void:
		if not _sent:
			_send_at_once()
			_sent = true
			if _client.request(HTTPClient.METHOD_GET, _path, _headers) != OK:
				_finish(HTTPRequest.RESULT_CONNECTION_ERROR)
		elif not _answered:
			# A reply without a body.
			if _answer():
				_finish(HTTPRequest.RESULT_SUCCESS, _code, _reply_headers)
		elif _length < 0:
			# The last chunk has arrived.
			_finish(HTTPRequest.RESULT_SUCCESS, _code, _reply_headers, _body)
		else:
			_finish(HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH, _code, _reply_headers)

	## The stack holds a small request back until the host acknowledges the TLS handshake,
	## which a host delays by tens of milliseconds.
	func _send_at_once() -> void:
		var stream: StreamPeer = _client.connection
		if stream is StreamPeerTLS:
			stream = (stream as StreamPeerTLS).get_stream()
		if stream is StreamPeerTCP:
			(stream as StreamPeerTCP).set_no_delay(true)

	## Takes the reply's status and headers. False when that ended the request.
	func _answer() -> bool:
		if not _client.has_response():
			_finish(HTTPRequest.RESULT_NO_RESPONSE)
			return false
		_answered = true
		_code = _client.get_response_code()
		_reply_headers = _client.get_response_headers()
		if _code in [301, 302, 303, 305, 307, 308]:
			_finish(HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED, _code, _reply_headers)
			return false
		return true

	func _read_body() -> void:
		if not _answered:
			if not _answer():
				return
			if not _client.is_response_chunked() and _client.get_response_body_length() == 0:
				_finish(HTTPRequest.RESULT_SUCCESS, _code, _reply_headers)
				return
			# -1 for a body that does not say its length.
			_length = _client.get_response_body_length()
			if _length > _limit:
				_finish(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, _code, _reply_headers)
				return
		_client.poll()
		if _client.get_status() != HTTPClient.STATUS_BODY:
			return
		_body.append_array(_client.read_response_body_chunk())
		if _body.size() > _limit:
			_finish(HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED, _code, _reply_headers)
		elif _body.size() == _length \
				or (_length < 0 and _client.get_status() == HTTPClient.STATUS_DISCONNECTED):
			_finish(HTTPRequest.RESULT_SUCCESS, _code, _reply_headers, _body)

	func _finish(result: int, code := 0, headers := PackedStringArray(), body := PackedByteArray()) -> void:
		done = true
		_let_go()
		request_completed.emit(result, code, headers, body)
