extends RefCounted
## Applies publisher trust to a verified manifest and persists local approvals.

const PINNED = preload("res://shell/trust/pinned.json")
const REVOKED = preload("res://shell/trust/revoked.json")
const APPROVAL_PATH: String = "user://trust.json"
const VERSION: int = 1

var _pinned: Dictionary = {}
var _revoked: Array = []
var _approved: Dictionary = {}
var _builtins_valid: bool
var _development_fingerprint: String
var _id_pattern := RegEx.create_from_string("\\A[a-z0-9][a-z0-9-]{0,63}\\z")
var _fingerprint_pattern := RegEx.create_from_string("\\A[0-9a-f]{64}\\z")


func _init(pinned: JSON = PINNED, revoked: JSON = REVOKED) -> void:
	_builtins_valid = _valid_pins(pinned.data) and _valid_revocations(revoked.data)
	if _builtins_valid:
		_pinned = pinned.data["publishers"]
		_revoked = revoked.data["fingerprints"]
	_load_approvals()
	if OS.is_debug_build():
		for arg: String in OS.get_cmdline_user_args():
			if arg.begins_with("--trust-fingerprint="):
				_development_fingerprint = arg.trim_prefix("--trust-fingerprint=")


func decide(publisher_id: String, _publisher_name: String, fingerprint: String) -> Dictionary:
	if not _builtins_valid:
		return {"verdict": "refuse", "reason": "invalid built-in publisher trust lists"}
	if fingerprint in _revoked:
		return {"verdict": "refuse", "reason": "This publisher's key was revoked"}
	if _pinned.has(publisher_id):
		if fingerprint in _pinned[publisher_id]["fingerprints"]:
			return {"verdict": "accept", "reason": ""}
		return {"verdict": "refuse", "reason": "Publisher key does not match"}
	if _approved.has(publisher_id):
		if fingerprint == _approved[publisher_id]["fingerprint"]:
			return {"verdict": "accept", "reason": ""}
		return {"verdict": "refuse", "reason": "Publisher key changed since you approved it"}
	if not _development_fingerprint.is_empty() and fingerprint == _development_fingerprint:
		return {"verdict": "accept", "reason": ""}
	return {"verdict": "ask", "reason": ""}


func approve(publisher_id: String, publisher_name: String, fingerprint: String, origin: String) -> Error:
	if not _valid_publisher(publisher_id, publisher_name) or not _valid_fingerprint(fingerprint) or origin.is_empty():
		return ERR_INVALID_PARAMETER
	var updated: Dictionary = _approved.duplicate()
	updated[publisher_id] = {
		"name": publisher_name,
		"fingerprint": fingerprint,
		"approved_unix": int(Time.get_unix_time_from_system()),
		"origin": origin,
	}
	return _save_approvals(updated)


func forget(publisher_id: String) -> Error:
	var updated: Dictionary = _approved.duplicate()
	if not updated.erase(publisher_id):
		return OK
	return _save_approvals(updated)


func approvals() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	for id: String in _approved:
		var entry: Dictionary = _approved[id].duplicate()
		entry["id"] = id
		entries.append(entry)
	return entries


func _load_approvals() -> void:
	var file := FileAccess.open(APPROVAL_PATH, FileAccess.READ)
	if file == null and FileAccess.get_open_error() == ERR_FILE_NOT_FOUND:
		return
	if file != null:
		var bytes: PackedByteArray = file.get_buffer(file.get_length())
		file.close()
		# Godot logs malformed UTF-8 while decoding. Report a single store error.
		var print_errors: bool = Engine.print_error_messages
		Engine.print_error_messages = false
		var source: String = bytes.get_string_from_utf8()
		var parser := JSON.new()
		var parsed: bool = source.to_utf8_buffer() == bytes and parser.parse(source) == OK
		Engine.print_error_messages = print_errors
		if parsed and _valid_approvals(parser.data):
			_approved = parser.data["publishers"]
			return
	print("[shell] ignoring corrupt user://trust.json")


func _save_approvals(updated: Dictionary) -> Error:
	var temporary: String = APPROVAL_PATH + ".tmp-" + Crypto.new().generate_random_bytes(16).hex_encode()
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	var contents: String = JSON.stringify({"version": VERSION, "publishers": updated}) + "\n"
	var written: bool = file.store_string(contents)
	file.close()
	var result: Error = ERR_FILE_CANT_WRITE
	if written and FileAccess.get_file_as_string(temporary) == contents:
		result = _replace_file(temporary)
	if result == OK:
		_approved = updated
	else:
		DirAccess.remove_absolute(temporary)
	return result


func _replace_file(temporary: String) -> Error:
	if OS.get_name() != "Windows":
		return DirAccess.rename_absolute(temporary, APPROVAL_PATH)
	# Godot 4.5's Windows rename deletes the destination first. Use Windows'
	# same-volume replacement and move operations to keep the rename atomic.
	var source: String = Marshalls.utf8_to_base64(ProjectSettings.globalize_path(temporary))
	var target: String = Marshalls.utf8_to_base64(ProjectSettings.globalize_path(APPROVAL_PATH))
	var script: String = (
		"$ErrorActionPreference='Stop';"
		+ "$source=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('%s'));"
		+ "$target=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('%s'));"
		+ "if ([IO.File]::Exists($target)) {[IO.File]::Replace($source,$target,[NullString]::Value)}"
		+ "else {[IO.File]::Move($source,$target)}"
	) % [source, target]
	var powershell: String = OS.get_environment("SystemRoot").path_join(
		"System32/WindowsPowerShell/v1.0/powershell.exe")
	var encoded: String = Marshalls.raw_to_base64(script.to_utf16_buffer())
	var status: int = OS.execute(powershell, ["-NoProfile", "-NonInteractive", "-EncodedCommand", encoded])
	return OK if status == 0 else ERR_FILE_CANT_WRITE


func _valid_pins(data: Variant) -> bool:
	if not data is Dictionary or data.size() != 1 or not data.get("publishers") is Dictionary:
		return false
	for id: Variant in data["publishers"]:
		var pin: Variant = data["publishers"][id]
		if not pin is Dictionary or pin.size() != 2 or not _valid_id(id) or not pin.get("name") is String \
				or not _valid_fingerprints(pin.get("fingerprints")):
			return false
	return true


func _valid_revocations(data: Variant) -> bool:
	return data is Dictionary and data.size() == 1 and _valid_fingerprints(data.get("fingerprints"))


func _valid_approvals(data: Variant) -> bool:
	if not data is Dictionary or not data.get("publishers") is Dictionary:
		return false
	var version: Variant = data.get("version")
	if not (version is int or version is float) or version != VERSION:
		return false
	for id: Variant in data["publishers"]:
		var entry: Variant = data["publishers"][id]
		if not entry is Dictionary or not _valid_publisher(id, entry.get("name")) \
				or not _valid_fingerprint(entry.get("fingerprint")):
			return false
		var origin: Variant = entry.get("origin")
		var time: Variant = entry.get("approved_unix")
		if not origin is String or origin.is_empty() or not (time is int or time is float) \
				or not is_finite(time) or time != floor(time):
			return false
	return true


func _valid_publisher(id: Variant, publisher_name: Variant) -> bool:
	return _valid_id(id) and publisher_name is String and publisher_name.length() >= 1 and publisher_name.length() <= 64


func _valid_id(id: Variant) -> bool:
	return id is String and _id_pattern.search(id) != null


func _valid_fingerprints(values: Variant) -> bool:
	if not values is Array:
		return false
	for fingerprint: Variant in values:
		if not _valid_fingerprint(fingerprint):
			return false
	return true


func _valid_fingerprint(fingerprint: Variant) -> bool:
	return fingerprint is String and _fingerprint_pattern.search(fingerprint) != null
