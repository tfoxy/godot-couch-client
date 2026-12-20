extends RefCounted

const AtomicFile = preload("res://shell/storage/atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const SettingsSchema = preload("res://shell/packs/settings_schema.gd")

const ROOT: String = "user://packs"
const PATH: String = ROOT + "/index.json"
const MAX_AGE_SECONDS: int = 30 * 24 * 60 * 60

var _clock: Callable
var _pack_id_pattern: RegEx = RegEx.create_from_string(r"\A[a-z0-9][a-z0-9-]{0,31}\z")
var _sha_pattern: RegEx = RegEx.create_from_string(r"\A[0-9a-f]{64}\z")


func _init(clock: Callable = Time.get_unix_time_from_system) -> void:
	_clock = clock


static func pack_dir(pack_id: String, sha: String) -> String:
	return ROOT.path_join(pack_id).path_join(sha)


func record_mount(manifest: Dictionary, inner_bytes: PackedByteArray) -> Error:
	var pack_id: String = manifest["packId"]
	var sha: String = manifest["sha256"]
	var result: Error = AtomicFile.write(pack_dir(pack_id, sha).path_join("manifest.json"), inner_bytes)
	if result != OK:
		return result
	var index: Dictionary = _load_index()
	var versions: Dictionary = index.get(pack_id, {})
	var publisher: Dictionary = manifest["publisher"]
	versions[sha] = {
		"packVersion": manifest["packVersion"],
		"publisherName": publisher["name"],
		"publisherId": publisher["id"],
		"size": manifest["size"],
		"lastUsedUnix": _clock.call(),
	}
	index[pack_id] = versions
	return _save_index(index)


func list_packs() -> Array[Dictionary]:
	var packs: Array[Dictionary] = []
	var index: Dictionary = _load_index()
	for pack_id: String in index:
		for sha: String in index[pack_id]:
			if not FileAccess.file_exists(pack_dir(pack_id, sha).path_join("pack.pck")):
				continue
			var entry: Dictionary = index[pack_id][sha]
			entry["packId"] = pack_id
			entry["sha256"] = sha
			packs.append(entry)
	packs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["packId"] != b["packId"]:
			return a["packId"] < b["packId"]
		if a["lastUsedUnix"] != b["lastUsedUnix"]:
			return a["lastUsedUnix"] > b["lastUsedUnix"]
		return a["sha256"] < b["sha256"])
	return packs


func newest_manifest(pack_id: String) -> Dictionary:
	for entry: Dictionary in list_packs():
		if entry["packId"] != pack_id:
			continue
		var path: String = pack_dir(pack_id, entry["sha256"]).path_join("manifest.json")
		var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if manifest is Dictionary and manifest.get("packId") == pack_id \
				and manifest.get("sha256") == entry["sha256"] and _valid_cached_settings(manifest):
			return manifest
	return {}


# Re-check cached settings by the manifest's own format; format 3 also carries presets. A cache row
# without a format is checked under the stricter format-2 rules.
static func _valid_cached_settings(manifest: Dictionary) -> bool:
	var format: Variant = manifest.get("format", 2)
	if format is float and format == floor(format):
		format = int(format)
	if not format is int or format not in [2, 3]:
		return false
	if not SettingsSchema.valid_settings(manifest.get("settings"), format):
		return false
	if format == 2:
		return not manifest.has("presets")
	return SettingsSchema.valid_presets(manifest.get("presets"), manifest.get("settings"))


func remove(pack_id: String, sha: String, mounted_sha: String) -> Error:
	if _pack_id_pattern.search(pack_id) == null or _sha_pattern.search(sha) == null:
		return ERR_INVALID_PARAMETER
	if sha == mounted_sha:
		return ERR_BUSY
	var index: Dictionary = _load_index()
	var result: Error = _remove_pack(pack_id, sha)
	if result != OK:
		return result
	_erase_entry(index, pack_id, sha)
	return _save_index(index)


func prune(mounted_sha: String) -> Error:
	var cache: DirAccess = DirAccess.open(ROOT)
	if cache == null:
		return OK
	var index: Dictionary = _load_index()
	var cutoff: float = float(_clock.call()) - MAX_AGE_SECONDS
	var changed: bool = false
	var first_error: Error = OK
	for pack_id: String in cache.get_directories():
		if cache.is_link(pack_id) or _pack_id_pattern.search(pack_id) == null:
			continue
		var folder: DirAccess = DirAccess.open(ROOT.path_join(pack_id))
		if folder == null:
			continue
		for sha: String in folder.get_directories():
			if sha == mounted_sha or folder.is_link(sha) or _sha_pattern.search(sha) == null:
				continue
			var versions: Dictionary = index.get(pack_id, {})
			var cached: Dictionary = versions.get(sha, {})
			var used: float = cached.get("lastUsedUnix", 0)
			if cached.is_empty():
				# Caches created by older shells have no index entry.
				used = FileAccess.get_modified_time(pack_dir(pack_id, sha).path_join("pack.pck"))
			if used > cutoff:
				continue
			var result: Error = _remove_pack(pack_id, sha)
			if result != OK:
				if first_error == OK:
					first_error = result
				continue
			changed = _erase_entry(index, pack_id, sha) or changed
	if changed:
		var result: Error = _save_index(index)
		if first_error == OK:
			first_error = result
	return first_error


func _load_index() -> Dictionary:
	var data: Variant = _read_json(PATH)
	if not data is Dictionary:
		return {}
	var index: Dictionary = {}
	for pack_id: String in data:
		if _pack_id_pattern.search(pack_id) == null or not data[pack_id] is Dictionary:
			continue
		var versions: Dictionary = {}
		for sha: String in data[pack_id]:
			var entry: Variant = data[pack_id][sha]
			if _sha_pattern.search(sha) != null and _valid_entry(entry):
				versions[sha] = entry
		if not versions.is_empty():
			index[pack_id] = versions
	return index


static func _valid_entry(entry: Variant) -> bool:
	if not entry is Dictionary:
		return false
	for key: String in ["packVersion", "publisherName", "publisherId"]:
		if not entry.get(key) is String:
			return false
	for key: String in ["size", "lastUsedUnix"]:
		var number: Variant = entry.get(key)
		if not (number is float or number is int) or not is_finite(number) \
				or number < 0 or number >= float(9223372036854775807):
			return false
	return true


static func _read_json(path: String) -> Variant:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	return null if file == null else JsonDocument.parse(file.get_buffer(file.get_length()))


static func _save_index(index: Dictionary) -> Error:
	return AtomicFile.write(PATH, (JsonDocument.stringify(index) + "\n").to_utf8_buffer())


static func _erase_entry(index: Dictionary, pack_id: String, sha: String) -> bool:
	var versions: Dictionary = index.get(pack_id, {})
	var erased: bool = versions.erase(sha)
	if versions.is_empty():
		index.erase(pack_id)
	return erased


static func _remove_pack(pack_id: String, sha: String) -> Error:
	var root: DirAccess = DirAccess.open("user://")
	if root == null or root.is_link("packs"):
		return ERR_CANT_OPEN
	var cache: DirAccess = DirAccess.open(ROOT)
	if cache == null:
		return OK if not root.dir_exists("packs") else ERR_CANT_OPEN
	if cache.is_link(pack_id):
		return ERR_CANT_OPEN
	var folder: DirAccess = DirAccess.open(ROOT.path_join(pack_id))
	if folder == null:
		return OK if not cache.dir_exists(pack_id) else ERR_CANT_OPEN
	if folder.is_link(sha):
		return folder.remove(sha)
	if not folder.dir_exists(sha):
		return OK
	return _remove_directory(pack_dir(pack_id, sha))


static func _remove_directory(path: String) -> Error:
	var directory: DirAccess = DirAccess.open(path)
	if directory == null:
		return ERR_CANT_OPEN
	directory.include_hidden = true
	for file: String in directory.get_files():
		var result: Error = directory.remove(file)
		if result != OK:
			return result
	for child: String in directory.get_directories():
		var result: Error = directory.remove(child) if directory.is_link(child) else _remove_directory(path.path_join(child))
		if result != OK:
			return result
	return DirAccess.remove_absolute(path)
