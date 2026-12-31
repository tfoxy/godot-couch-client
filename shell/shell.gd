extends Node
## A generic script-pack loader. Native libraries belong to the installed shell.

const Texts = preload("res://shell/ui/texts.gd")

const ShellApi = preload("res://shell/api/shell_api.gd")
const ShellApiV2 = preload("res://shell/api/shell_api_v2.gd")
const Manifest = preload("res://shell/packs/manifest.gd")
const PackIndex = preload("res://shell/packs/pack_index.gd")
const PackSettings = preload("res://shell/storage/pack_settings.gd")
const PckCheck = preload("res://shell/packs/pck_check.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")
const ApprovePublisher = preload("res://shell/ui/approve_publisher.gd")
const APPROVE_PUBLISHER_SCENE = preload("res://shell/ui/approve_publisher.tscn")

const HostOrigin = preload("res://shell/net/host_origin.gd")
const SavedHosts = preload("res://shell/net/saved_hosts.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const HostsScreen = preload("res://shell/ui/hosts_screen.gd")
const PacksScreen = preload("res://shell/ui/packs_screen.gd")
const ConfirmDialog = preload("res://shell/ui/confirm_dialog.gd")
const PackSettingsScreen = preload("res://shell/ui/pack_settings_screen.gd")
const ConnectingView = preload("res://shell/ui/connecting_view.gd")

enum State { HOSTS, CONNECTING, APPROVE, RUNNING, SUSPENDED }

signal state_changed(state: State)

static var _mounted_sha: String = ""

var _state: State = State.HOSTS
var _pack_index: PackIndex = PackIndex.new()
var _set_keep_screen_on: Callable = DisplayServer.screen_set_keep_on
var _settings: PlayerSettings = PlayerSettings.new()
var _saved_hosts: SavedHosts = SavedHosts.new()
var _arguments: Dictionary
var _http: HTTPRequest
var _entry: Node
var _active_api_v2: ShellApiV2
var _app_focused: bool = true
var _app_paused: bool = false
var _session_origin: String
var _session_host_name: String
var _resume_requested: bool

@onready var _session: Node = $Session
@onready var _hosts: HostsScreen = $HostsScreen
@onready var _packs: PacksScreen = $PacksScreen
@onready var _pack_settings: PackSettingsScreen = $PackSettingsScreen
@onready var _connecting: ConnectingView = $ConnectingView
@onready var _leave_dialog: ConfirmDialog = $LeaveSession


func _ready() -> void:
	_hosts.settings = _settings
	_hosts.saved_hosts = _saved_hosts
	_hosts.host_selected.connect(_connect_host)
	_hosts.packs_requested.connect(_show_packs)
	_packs.pack_index = _pack_index
	_packs.closed.connect(_close_packs)
	_packs.settings_requested.connect(_show_pack_settings)
	_pack_settings.closed.connect(_close_pack_settings)
	var prune_result: Error = _pack_index.prune(_mounted_sha)
	if prune_result != OK:
		print("[shell] could not clean up cached packs: " + error_string(prune_result))
	_connecting.cancelled.connect(_cancel_connection)
	_leave_dialog.confirmed.connect(_leave_by_user)
	_arguments = launch_options(OS.get_cmdline_user_args(), OS.is_debug_build())
	var origin: String = _arguments.origin
	if origin.is_empty():
		_show_hosts(Texts.t("packs.invalid_host_origin") if _arguments.has_origin else "")
	else:
		var host_name: String = origin
		for host: Dictionary in _saved_hosts.list():
			if host.origin == origin and not host.name.is_empty():
				host_name = host.name
				break
		_connect_host(origin, host_name)


static func launch_options(args: PackedStringArray, debug_build: bool) -> Dictionary:
	var options: Dictionary = {"origin": "", "has_origin": false, "pack_base": "", "auto_approve": false}
	var host_override: String = ""
	for arg: String in args:
		if arg.begins_with("--connect="):
			options.origin = HostOrigin.normalize(arg.trim_prefix("--connect="))
			options.has_origin = true
		elif debug_build and arg.begins_with("--pack-base="):
			options.pack_base = arg.trim_prefix("--pack-base=").trim_suffix("/")
		elif debug_build and arg.begins_with("--host-origin="):
			host_override = arg.trim_prefix("--host-origin=")
		elif debug_build and arg.begins_with("--player-name="):
			options.player_name = PlayerSettings.trim_name(arg.trim_prefix("--player-name="))
		elif debug_build and arg == "--auto-approve-for-test":
			options.auto_approve = true
	if not options.has_origin and not host_override.is_empty():
		options.origin = HostOrigin.normalize(host_override)
		options.has_origin = true
	elif not options.has_origin and not options.pack_base.is_empty():
		options.origin = HostOrigin.normalize(_origin_from_base(options.pack_base))
		if options.origin.is_empty():
			options.origin = "http://127.0.0.1:13337"
		options.has_origin = true
	return options


static func restart_arguments(
		engine_args: PackedStringArray, user_args: PackedStringArray, origin: String,
		headless: bool) -> PackedStringArray:
	var args: PackedStringArray = []
	for arg: String in engine_args:
		if not _is_connect_argument(arg):
			args.append(arg)
	if headless and not args.has("--headless"):
		args.append("--headless")
	args.append("--")
	for arg: String in user_args:
		if not _is_connect_argument(arg):
			args.append(arg)
	args.append("--connect=" + origin)
	return args


static func _is_connect_argument(arg: String) -> bool:
	return arg == "--connect" or arg.begins_with("--connect=")


func _connect_host(origin: String, host_name: String) -> void:
	if _state not in [State.HOSTS, State.SUSPENDED]:
		return
	_hosts.dismiss()
	_connecting.present(host_name)
	var http := HTTPRequest.new()
	http.timeout = 30.0
	add_child(http)
	_http = http
	_set_state(State.CONNECTING)
	var base: String = _arguments.pack_base if not _arguments.pack_base.is_empty() else origin
	var response: Dictionary = await _fetch(http, base + "/client-pack/manifest.json")
	if response.is_empty():
		return
	var signed_manifest: Dictionary = Manifest.verify(response["body"], ShellApi.CORE_API_MIN, ShellApi.CORE_API_MAX)
	if signed_manifest.has("error") or not signed_manifest.has_all(["manifest", "fingerprint"]):
		var reason: String = signed_manifest.get("error", Texts.t("packs.invalid_signed_manifest"))
		match signed_manifest.get("core_api_direction"):
			"too_new":
				reason = Texts.t("packs.this_host_needs_a_newer_app_update")
			"too_old":
				reason = Texts.t("packs.this_host_s_pack_is_too_old")
		_refuse(reason)
		return
	var manifest: Dictionary = signed_manifest["manifest"]
	var publisher: Dictionary = manifest["publisher"]
	var fingerprint: String = signed_manifest["fingerprint"]
	var trust_store := TrustStore.new()
	var trust: Dictionary = trust_store.decide(publisher["id"], publisher["name"], fingerprint)
	if trust["verdict"] == "ask":
		var approved: bool = await _ask_publisher(publisher, fingerprint, origin, _arguments.auto_approve)
		if not approved:
			_refuse(Texts.t("packs.publisher_not_approved"))
			return
		# An approval in another launch may have changed trust while the prompt was open.
		trust_store = TrustStore.new()
		trust = trust_store.decide(publisher["id"], publisher["name"], fingerprint)
		if trust["verdict"] == "ask" \
				and trust_store.approve(publisher["id"], publisher["name"], fingerprint, origin) != OK:
			_refuse(Texts.t("packs.cannot_save_publisher_approval"))
			return
	if trust["verdict"] == "refuse":
		_refuse(trust["reason"])
		return
	if _state == State.APPROVE:
		_connecting.present(host_name)
		_set_state(State.CONNECTING)

	var sha: String = manifest["sha256"]
	var pack_id: String = manifest["packId"]
	var size: int = int(manifest["size"])
	var path: String = PackIndex.pack_dir(pack_id, sha).path_join("pack.pck")
	var bytes: PackedByteArray = _read_cached_pack(path, sha, size)
	var download: bool = bytes.is_empty()
	if download:
		print("[shell] downloading pack sha256=%s" % sha)
		http.body_size_limit = size
		response = await _fetch(http, base + "/client-pack/" + sha + ".pck")
		if response.is_empty():
			return
		bytes = response["body"]
		if Manifest.sha256(bytes).hex_encode() != sha:
			_refuse(Texts.t("packs.sha256_mismatch_pack_not_loaded"))
			return

	var directory_error: String = PckCheck.check(bytes, pack_id)
	if not directory_error.is_empty():
		_refuse(directory_error)
		return
	if download and not _write_cached_pack(path, bytes):
		_refuse(Texts.t("packs.cannot_write_pack_cache"))
		return
	print("[shell] sha256 verified: %s" % sha)
	if not _mounted_sha.is_empty() and sha != _mounted_sha:
		_relaunch(origin)
		return
	_mount(path, manifest, signed_manifest["inner_bytes"], origin, host_name, signed_manifest["core_api"])


func _ask_publisher(publisher: Dictionary, fingerprint: String, origin: String, auto_approve: bool) -> bool:
	var screen := APPROVE_PUBLISHER_SCENE.instantiate() as ApprovePublisher
	_connecting.hide()
	add_child(screen)
	screen.show_publisher(publisher["id"], publisher["name"], fingerprint, origin)
	print("[shell] awaiting publisher approval: " + publisher["id"])
	_set_state(State.APPROVE)
	if auto_approve:
		if DisplayServer.window_can_draw():
			RenderingServer.frame_post_draw.connect(screen.approve_for_test, CONNECT_ONE_SHOT | CONNECT_DEFERRED)
		else:
			screen.approve_for_test.call_deferred()
	var approved: bool = await screen.decided
	screen.queue_free()
	return approved


static func _origin_from_base(base: String) -> String:
	# A debug pack base used without a host argument can also name the host.
	var scheme_end: int = base.find("://")
	if scheme_end < 0:
		return ""
	var authority_start: int = scheme_end + 3
	var authority: String = base.substr(authority_start).get_slice("/", 0)
	return (base.left(authority_start) + authority.substr(authority.rfind("@") + 1)).to_lower()


func _read_cached_pack(path: String, sha: String, size: int) -> PackedByteArray:
	if not FileAccess.file_exists(path):
		return PackedByteArray()
	var file := FileAccess.open(path, FileAccess.READ)
	var bytes := PackedByteArray()
	if file != null and file.get_length() <= size:
		bytes = file.get_buffer(file.get_length())
		if not bytes.is_empty() and Manifest.sha256(bytes).hex_encode() == sha:
			print("[shell] cache hit sha256=%s" % sha)
			return bytes
	print("[shell] cached pack sha256 mismatch; downloading again")
	return PackedByteArray()


func _write_cached_pack(path: String, bytes: PackedByteArray) -> bool:
	if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK:
		return false
	var temporary: String = path + ".tmp-" + Crypto.new().generate_random_bytes(16).hex_encode()
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return false
	var written: bool = file.store_buffer(bytes)
	file.close()
	if written and DirAccess.rename_absolute(temporary, path) == OK:
		return true
	DirAccess.remove_absolute(temporary)
	return false


func _mount(path: String, manifest: Dictionary, inner_bytes: PackedByteArray, origin: String,
		host_name: String, core_api: int) -> void:
	if _mounted_sha.is_empty():
		if not ProjectSettings.load_resource_pack(path, false):
			_refuse(Texts.t("packs.load_resource_pack_failed"))
			return
		_mounted_sha = manifest["sha256"]
		print("[shell] load_resource_pack succeeded: %s" % path)
	var index_result: Error = _pack_index.record_mount(manifest, inner_bytes)
	if index_result != OK:
		print("[shell] could not update pack index: " + error_string(index_result))
	var scene := load(manifest["entry"]) as PackedScene
	if scene == null or not scene.can_instantiate():
		_refuse(Texts.t("packs.entry_scene_unavailable"))
		return
	var instance: Node = scene.instantiate()
	if not instance.has_method("_shell_init") or instance.get_method_argument_count("_shell_init") != 1:
		instance.free()
		_refuse(Texts.t("packs.entry_scene_must_implement_shell_init_api"))
		return
	var player_name: String = _arguments.get("player_name", _settings.player_name)
	var api: ShellApi
	if core_api == 2:
		var api_v2 := ShellApiV2.new(manifest["packId"], origin, player_name, _set_keep_screen_on)
		if not api_v2._start_settings(manifest):
			instance.free()
			_refuse(Texts.t("packs.could_not_load_pack_settings"))
			return
		_active_api_v2 = api_v2
		api_v2._set_metrics_active(_app_focused and not _app_paused)
		api = api_v2
	else:
		api = ShellApi.new(manifest["packId"], origin, player_name, _set_keep_screen_on)
		api.settings = PackSettings.load_values(manifest["packId"], manifest["settings"],
			manifest["format"], manifest.get("presets", []))
	api.set_keep_screen_on(_settings.keep_screen_on)
	api.left.connect(_leave_session.bind(instance), CONNECT_DEFERRED | CONNECT_ONE_SHOT)
	instance.call("_shell_init", api)
	print("[shell] verified pack version=%s sha256=%s" % [manifest["packVersion"], manifest["sha256"]])
	_finish_connection()
	_entry = instance
	_session_origin = origin
	_session_host_name = host_name
	instance.process_mode = Node.PROCESS_MODE_PAUSABLE
	_session.add_child(instance)
	_saved_hosts.remember(origin, host_name)
	_set_state(State.RUNNING)


func _fetch(http: HTTPRequest, url: String) -> Dictionary:
	if http != _http:
		return {}
	var error: Error = http.request(url)
	if error != OK:
		_refuse(Texts.t("packs.http_error", {"error": error_string(error)}))
		return {}
	var result: Array = await http.request_completed
	if http != _http:
		return {}
	if result[0] == HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
		_refuse(Texts.t("packs.pack_body_exceeds_manifest_size"))
		return {}
	if result[0] != HTTPRequest.RESULT_SUCCESS or result[1] != 200:
		print("[shell] HTTP failed: result=%s status=%s url=%s" % [result[0], result[1], url])
		_refuse(fetch_error_text(result[0], result[1]))
		return {}
	return {"body": result[3]}


## Plain words for the hosts screen; the log line keeps the raw result, status and URL.
static func fetch_error_text(result: int, status: int) -> String:
	match result:
		HTTPRequest.RESULT_SUCCESS:
			return Texts.t("packs.http_status", {"status": status})
		HTTPRequest.RESULT_CANT_CONNECT, HTTPRequest.RESULT_CANT_RESOLVE, \
				HTTPRequest.RESULT_CONNECTION_ERROR, HTTPRequest.RESULT_NO_RESPONSE:
			return Texts.t("packs.could_not_reach_the_host")
		HTTPRequest.RESULT_TIMEOUT:
			return Texts.t("hosts.timeout")
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return Texts.t("packs.could_not_make_a_secure_connection_to")
	return Texts.t("packs.could_not_download_from_the_host")


func _set_state(state: State) -> void:
	_state = state
	state_changed.emit(state)


func _finish_connection() -> void:
	if _http != null:
		_http.queue_free()
		_http = null
	_connecting.hide()


func _cancel_connection() -> void:
	if _state != State.CONNECTING or _http == null:
		return
	var request: HTTPRequest = _http
	request.cancel_request()
	_show_hosts(Texts.t("packs.connection_cancelled"))
	# HTTPRequest does not emit on cancellation. Resume the pending fetch so it can exit.
	request.request_completed.emit(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())


func _show_hosts(reason: String) -> void:
	_finish_connection()
	_session_origin = ""
	_session_host_name = ""
	_set_keep_screen_on.call(false)
	_hosts.present(reason)
	_set_state(State.HOSTS)


func _show_packs() -> void:
	_hosts.dismiss()
	_packs.mounted_sha = _mounted_sha
	_packs.present()


func _close_packs() -> void:
	_packs.hide()
	_hosts.present("")


func _show_pack_settings(manifest: Dictionary) -> void:
	_packs.hide()
	_pack_settings.present(manifest)


func _close_pack_settings() -> void:
	_pack_settings.hide()
	_packs.present()


func _refuse(reason: String) -> void:
	print("[shell] refused: " + reason)
	_show_hosts(reason)


func _relaunch(origin: String) -> void:
	var headless: bool = DisplayServer.get_name() == "headless"
	OS.set_restart_on_exit(true, restart_arguments(
		OS.get_cmdline_args(), OS.get_cmdline_user_args(), origin, headless))
	get_tree().quit(0)


func _input(event: InputEvent) -> void:
	if _state == State.RUNNING and event is InputEventKey and event.pressed and not event.echo \
			and event.keycode == KEY_ESCAPE and not OS.has_feature("mobile"):
		get_viewport().set_input_as_handled()
		_confirm_leave()


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_APPLICATION_FOCUS_OUT:
			_app_focused = false
			if _active_api_v2 != null:
				_active_api_v2._set_metrics_active(false)
		NOTIFICATION_APPLICATION_FOCUS_IN:
			_app_focused = true
			if _active_api_v2 != null:
				_active_api_v2._set_metrics_active(not _app_paused)
		NOTIFICATION_APPLICATION_PAUSED:
			_app_paused = true
			_resume_requested = false
			if _active_api_v2 != null:
				_active_api_v2._set_metrics_active(false)
			if _state == State.RUNNING:
				_suspend_session()
		NOTIFICATION_APPLICATION_RESUMED:
			_app_paused = false
			if _active_api_v2 != null:
				_active_api_v2._set_metrics_active(_app_focused)
			if _state == State.SUSPENDED and not _resume_requested:
				_resume_requested = true
				_resume_session.call_deferred()
		NOTIFICATION_WM_GO_BACK_REQUEST:
			if _state == State.RUNNING:
				_confirm_leave()
			elif is_node_ready() and _pack_settings.visible:
				_close_pack_settings()
			elif is_node_ready() and _packs.visible:
				if not _packs.dismiss_prompt():
					_close_packs()


func _suspend_session() -> void:
	var entry: Node = _detach_entry()
	entry.free()
	_set_keep_screen_on.call(false)
	_set_state(State.SUSPENDED)


func _resume_session() -> void:
	if _state == State.SUSPENDED and _resume_requested:
		_resume_requested = false
		_connect_host(_session_origin, _session_host_name)


func _confirm_leave() -> void:
	if _leave_dialog.visible:
		_leave_dialog.hide()
	else:
		_leave_dialog.popup_centered()


func _leave_by_user() -> void:
	print("[pack] leaving: left by user")
	_leave_session(Texts.t("session.left"), _entry)


func _leave_session(reason: String, entry: Node) -> void:
	if _state != State.RUNNING or _entry != entry:
		return
	_detach_entry().queue_free()
	_show_hosts(reason)


func _detach_entry() -> Node:
	_leave_dialog.hide()
	var entry: Node = _entry
	_entry = null
	_end_api_v2()
	# Godot blocks changes to the shell's children while propagating application
	# notifications. The session node can release its entry during the pause.
	_session.remove_child(entry)
	get_tree().paused = false
	return entry


func _exit_tree() -> void:
	_end_api_v2()


func _end_api_v2() -> void:
	if _active_api_v2 != null:
		_active_api_v2._close_metrics()
		_active_api_v2 = null


func _enter_tree() -> void:
	Texts.localize_scene(self)
