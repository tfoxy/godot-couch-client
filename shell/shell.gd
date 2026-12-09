extends Node
## A generic script-pack loader. Native libraries belong to the installed shell.

const ShellApi = preload("res://shell/api/shell_api.gd")
const Manifest = preload("res://shell/packs/manifest.gd")
const PckCheck = preload("res://shell/packs/pck_check.gd")
const TrustStore = preload("res://shell/trust/trust_store.gd")

static var _pack_mounted: bool = false

var _http: HTTPRequest


func _ready() -> void:
	if _pack_mounted:
		_refuse("a pack is already mounted")
		return
	_http = HTTPRequest.new()
	_http.timeout = 30.0
	add_child(_http)
	var base := "http://127.0.0.1:8765"
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--pack-base="):
			base = arg.trim_prefix("--pack-base=").trim_suffix("/")
	var response: Dictionary = await _fetch(base + "/client-pack/manifest.json")
	if response.is_empty():
		return
	var signed_manifest: Dictionary = Manifest.verify(response["body"], ShellApi.CORE_API)
	if signed_manifest.has("error") or not signed_manifest.has_all(["manifest", "fingerprint"]):
		_refuse(signed_manifest.get("error", "invalid signed manifest"))
		return
	var manifest: Dictionary = signed_manifest["manifest"]
	var publisher: Dictionary = manifest["publisher"]
	var fingerprint: String = signed_manifest["fingerprint"]
	var trust_store := TrustStore.new()
	var trust: Dictionary = trust_store.decide(publisher["id"], publisher["name"], fingerprint)
	match trust["verdict"]:
		"refuse":
			_refuse(trust["reason"])
			return
		"ask":
			_refuse("unknown publisher (approval UI pending)")
			return

	var sha: String = manifest["sha256"]
	var pack_id: String = manifest["packId"]
	var size: int = int(manifest["size"])
	var path := "user://packs/%s/%s/pack.pck" % [pack_id, sha]
	var bytes: PackedByteArray = _read_cached_pack(path, sha, size)
	var download: bool = bytes.is_empty()
	if download:
		print("[shell] downloading pack sha256=%s" % sha)
		_http.body_size_limit = size
		response = await _fetch(base + "/client-pack/" + sha + ".pck")
		if response.is_empty():
			return
		bytes = response["body"]
		if Manifest.sha256(bytes).hex_encode() != sha:
			_refuse("sha256 mismatch; pack not loaded")
			return

	var directory_error: String = PckCheck.check(bytes, pack_id)
	if not directory_error.is_empty():
		_refuse(directory_error)
		return
	if download and not _write_cached_pack(path, bytes):
		_refuse("cannot write pack cache")
		return
	print("[shell] sha256 verified: %s" % sha)
	_mount(path, manifest)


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


func _mount(path: String, manifest: Dictionary) -> void:
	if _pack_mounted:
		_refuse("a pack is already mounted")
		return
	if not ProjectSettings.load_resource_pack(path, false):
		_refuse("load_resource_pack failed")
		return
	_pack_mounted = true
	print("[shell] load_resource_pack succeeded: %s" % path)
	var scene := load(manifest["entry"]) as PackedScene
	if scene == null or not scene.can_instantiate():
		_refuse("entry scene unavailable")
		return
	var instance: Node = scene.instantiate()
	if not instance.has_method("_shell_init") or instance.get_method_argument_count("_shell_init") != 1:
		instance.free()
		_refuse("entry scene must implement _shell_init(api)")
		return
	var api: RefCounted = ShellApi.new(get_tree(), manifest["packId"])
	instance.call("_shell_init", api)
	print("[shell] verified pack version=%s sha256=%s" % [manifest["packVersion"], manifest["sha256"]])
	add_child(instance)


func _fetch(url: String) -> Dictionary:
	var error := _http.request(url)
	if error != OK:
		_refuse("HTTP request failed: " + error_string(error))
		return {}
	var result: Array = await _http.request_completed
	if result[0] == HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
		_refuse("pack body exceeds manifest size")
		return {}
	if result[0] != HTTPRequest.RESULT_SUCCESS or result[1] != 200:
		_refuse("HTTP failed: result=%s status=%s url=%s" % [result[0], result[1], url])
		return {}
	return {"body": result[3]}


func _refuse(reason: String) -> void:
	print("[shell] refused: " + reason)
	get_tree().quit(1)
