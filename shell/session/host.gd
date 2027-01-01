extends Node
## A connection owns its request. Freeing this node also cancels outstanding downloads.

const Texts = preload("res://shell/ui/texts.gd")

const HostOrigin = preload("res://shell/net/host_origin.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const View = preload("res://shell/session/view.gd")
const PolledDownloads = preload("res://shell/session/polled_downloads.gd")
const ROUTES := {"offer": "/client/session/offer.json", "profile": "/client/session/profile.json",
	"predictor": "/client/session/predictor.wasm", "players": "/client/session/players.json"}
const LIMITS := {"offer": 16384, "profile": 65536, "predictor": 524288, "players": 65536}
# Asks a host for what session minor 1 adds. A host that predates minors ignores
# the query and offers no minor.
const MINOR_QUERY := "?minor=1"
static var _relay: RegEx = RegEx.create_from_string(r"\A/render-stream/[0-9a-fA-F]{32}\z")

var origin: String
var core: RefCounted
## Absolute URL from this offer's origin and the path accepted by the core.
var other_page := ""
# Set by the negotiated offer: the receiver runs the host's shaders.
var host_shaders := false
var lang := ""
## Device choices to apply to each new receiver.
var picture_resolution := 1.0
var static_shaders := false
var static_particles := false
var static_background := false
## Not asked for this time, because the app ended while they started.
var shaders_refused := false
## Where downloads go while `eager` is on: a way back that holds the old picture.
var polled := PolledDownloads.new()
# Only the last verified file of each kind, for the life of this host.
var _verified: Dictionary[String, Dictionary] = {}
var _latest: Dictionary[String, int] = {}


func _init(address: String) -> void:
	origin = HostOrigin.session_origin(address)
	core = ClassDB.instantiate(&"CouchCore") as RefCounted
	add_child(polled)


func is_secure() -> bool:
	return origin.begins_with("https://")


func open_other_page() -> void:
	if not other_page.is_empty():
		_open_url(other_page)


func _open_url(url: String) -> void:
	OS.shell_open(url)


func _socket_origin() -> String:
	return "ws" + origin.trim_prefix("http")


func control_url() -> String:
	return _socket_origin() + "/client/session/control" if not origin.is_empty() else ""


func relay(descriptor: Dictionary) -> Dictionary:
	var base: String = descriptor.get("resourceBase", "")
	if origin.is_empty() or _relay.search(base) == null or descriptor.get("url") != base + "/ws":
		return {}
	var result: Dictionary = descriptor.duplicate(true)
	result["resourceBase"] = origin + base
	result["url"] = _socket_origin() + base + "/ws"
	# The relay's receiver takes no other endpoint.
	result.erase("webTransport")
	# The sound track's credential is not the receiver's.
	result.erase("audio")
	return result


## `connect_timeout_ms` shortens the receiver's wait for its first connection.
func create_view(connect_timeout_ms := 0) -> View:
	if origin.is_empty():
		return null
	var directory := ProjectSettings.globalize_path("user://sessions/" + origin.sha256_text())
	var cache := directory.path_join("cache")
	if DirAccess.make_dir_recursive_absolute(cache) != OK:
		return null
	var options: Dictionary[String, String] = {
		"RS_RECEIVER_OUT": directory.path_join("applied.json"),
		"RS_RECEIVER_CACHE_DIR": cache,
		"RS_RECEIVER_CACHE_MODE": "warm",
		"RS_RECEIVER_LOG": "summary",
		"RS_RECEIVER_RECEIVED_MAX_BYTES": "0",
		"RS_RECEIVER_MEMORY_BUDGET_BYTES": "134217728",
	}
	if connect_timeout_ms > 0:
		options["RS_RECEIVER_CONNECT_TIMEOUT"] = str(connect_timeout_ms)
	var view := View.new(options)
	view.parameters_only = not host_shaders
	view.reject_resource_redirects = true
	view.backing_scale = picture_resolution
	view.static_shaders = static_shaders
	view.static_particles = static_particles
	# Even false requests the background group, so it can be held still later.
	view.static_background = static_background
	view.fit_presentation = true
	view.live_client().origin = origin
	return view


static func refusal_text(code: String, text: String) -> String:
	match code:
		"access-off":
			return Texts.t("join.access_off")
		"picture-unsupported":
			return Texts.t("join.picture_unsupported")
	return text


func start(installed: Array = ["stream"], preference: String = "C", current := Callable()) -> Dictionary:
	var requested := Texts.language
	var result := await _offer(installed, preference, current, requested)
	if result.has("error"):
		return result
	var offered: Array = result.get("languages", [])
	var chosen := Texts.host_language(offered)
	# English can be the UI fallback without being a device preference.
	if chosen != requested and (not chosen.is_empty() or requested in offered):
		# Only the offer for this language describes the matching profile bytes.
		core.call(&"call_value", "session_event", JSON.stringify({
			"viewGeneration": result.viewGeneration, "event": {"type": "disconnect"}}))
		result = await _offer(installed, preference, current, chosen)
		if result.has("error"):
			return result
	lang = chosen if chosen in result.get("languages", []) else ""
	return result


func _offer(installed: Array, preference: String, current: Callable, requested: String) -> Dictionary:
	var query := MINOR_QUERY if requested.is_empty() else MINOR_QUERY + "&lang=" + requested
	var response: Dictionary = await _read("offer", LIMITS.offer, query)
	if current.is_valid() and not current.call():
		return {"error": "cancelled"}
	other_page = ""
	lang = ""
	if response.has("error"):
		return response
	var bytes: PackedByteArray = response.bytes
	if not _valid_text(bytes):
		return {"error": "invalid_offer"}
	var input: Dictionary = {"offer": bytes.get_string_from_utf8(), "installed": installed, "preference": preference}
	var result: Dictionary = core.call(&"call_value", "session_start", JSON.stringify(input))
	if result.has("otherPage"):
		other_page = origin + result.otherPage
	if result.get("error") == "invalid_offer":
		# A refused offer, rather than a reply that is no offer at all.
		var document: Variant = JsonDocument.parse(bytes)
		result["isOffer"] = document is Dictionary and document.has("sessionVersion")
	host_shaders = result.get("hostShaders", false)
	return result


static func _valid_text(bytes: PackedByteArray) -> bool:
	var raw: String = bytes.get_string_from_ascii()
	# Godot strips a leading UTF-8 BOM. Session v1 requires the original JSON text.
	return bytes.slice(0, 3) != PackedByteArray([239, 187, 191]) and raw.length() == bytes.size() \
			and JsonDocument._utf8.search(raw) != null


func players() -> Dictionary:
	var response := await _read("players", LIMITS.players, "?lang=" + lang if not lang.is_empty() else "")
	if response.has("error"):
		return {"error": "unavailable", "text": Texts.t("join.players_failed")}
	var bytes: PackedByteArray = response.bytes
	if not _valid_text(bytes):
		return {"error": "invalid_players", "text": Texts.t("join.invalid_player_list")}
	var result: Dictionary = core.call(&"call_value", "session_players",
			JSON.stringify({"text": bytes.get_string_from_utf8()}))
	if result.get("error") == "invalid_players":
		result.text = Texts.t("join.invalid_player_list")
	return result


## Only paths from session_players reach here. As for offers, refuse all redirects.
func player_icon(path: String) -> Dictionary:
	var response := await _download(path, 256 * 1024)
	if response.get("type") not in ["image/png", "image/webp"]:
		return {}
	return response


## `minor` is the negotiated session minor, or 0: a host that has one describes
## its profile for the query.
func artifact(kind: String, spec: Dictionary, minor := 0) -> Dictionary:
	if kind != "profile" and not (kind == "predictor" and is_secure()):
		return {"error": "invalid_artifact"}
	# Even a cache hit supersedes a read still in flight from before suspension.
	var request := int(_latest.get(kind, 0)) + 1
	_latest[kind] = request
	var size: int = int(spec.get("bytes", 0))
	var digest: String = spec.get("sha256", "")
	var source := origin
	var kept: Dictionary = _verified.get(kind, {})
	if kept.get("origin") == source and kept.sha256 == digest and kept.bytes.size() == size:
		return {"bytes": kept.bytes.duplicate()}
	var query := MINOR_QUERY if kind == "profile" and minor > 0 else ""
	if not query.is_empty() and not lang.is_empty():
		query += "&lang=" + lang
	var response: Dictionary = await _read(kind, size, query)
	if response.has("error"):
		return response
	var bytes: PackedByteArray = response.bytes
	if not matches(bytes, size, digest):
		return {"error": "artifact_mismatch"}
	# PackedByteArray is passed by reference. Callers must not change the verified copy.
	if request == _latest[kind]:
		_verified[kind] = {"origin": source, "sha256": digest, "bytes": bytes.duplicate()}
	return response


static func matches(bytes: PackedByteArray, size: int, expected: String) -> bool:
	if bytes.size() != size or size <= 0:
		return false
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(bytes)
	return hash.finish().hex_encode() == expected


func _read(kind: String, limit: int, query := "") -> Dictionary:
	if origin.is_empty() or limit < 1 or limit > int(LIMITS[kind]):
		return {"error": "invalid_request"}
	return await _download(str(ROUTES[kind]) + query, limit, kind == "offer")


func _download(path: String, limit: int, offer := false) -> Dictionary:
	var headers := PackedStringArray(["Cache-Control: no-store"])
	var download: Node
	var error: Error
	if polled.eager:
		var request := PolledDownloads.Request.new()
		polled.add_child(request)
		error = request.request(origin + path, headers, limit)
		download = request
	else:
		var http := HTTPRequest.new()
		http.timeout = 15.0
		http.max_redirects = 0
		http.body_size_limit = limit
		http.accept_gzip = false
		add_child(http)
		error = http.request(origin + path, headers)
		download = http
	if error != OK:
		download.queue_free()
		return {"error": "unavailable"}
	var reply: Array = await Signal(download, &"request_completed")
	download.queue_free()
	if reply[0] != HTTPRequest.RESULT_SUCCESS:
		var failure := {"error": "unavailable", "result": reply[0]}
		# An error page over the body limit still says how the host answered.
		if reply[1] != 0:
			failure.status = reply[1]
		return failure
	if offer and reply[1] in [404, 410]:
		return {"error": "legacy"}
	if reply[1] != 200:
		return {"error": "refused", "status": reply[1]}
	var result := {"bytes": reply[3]}
	for header: String in reply[2]:
		if header.get_slice(":", 0).to_lower() == "content-type":
			result.type = header.get_slice(":", 1).get_slice(";", 0).strip_edges().to_lower()
	return result
