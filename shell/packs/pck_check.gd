extends RefCounted
## Checks a standalone Godot PCK directory before Godot sees the archive.

const Texts = preload("res://shell/ui/texts.gd")

const HEADER_SIZE: int = 104
const MAGIC: int = 0x43504447  # GDPC
const PACK_DIR_ENCRYPTED: int = 1
const PACK_SPARSE_BUNDLE: int = 4
const PACK_FILE_ENCRYPTED: int = 1
const PACK_FILE_REMOVAL: int = 2
const PACK_FILE_DELTA: int = 4  # A patch to another pack. Read by Godot 4.6 and later, whatever the header version.
const ENTRY_METADATA_SIZE: int = 36  # Offset, size, MD5 and flags.
const CLASS_CACHE: String = "res://.godot/global_script_class_cache.cfg"
const IGNORED_FILES: Array[String] = ["res://project.binary", CLASS_CACHE, "res://.godot/uid_cache.bin"]
const NATIVE_EXTENSIONS: Array[String] = ["so", "dll", "dylib", "dex", "jar", "apk", "aar", "gdextension"]


static func check(bytes: PackedByteArray, pack_id: String) -> String:
	var length: int = bytes.size()
	if length < HEADER_SIZE or bytes.decode_u32(0) != MAGIC or bytes.decode_u32(4) not in [3, 4]:
		return Texts.t("packs.pck_must_start_with_a_version_3")
	if bytes.decode_u32(20) & (PACK_DIR_ENCRYPTED | PACK_SPARSE_BUNDLE):
		return Texts.t("packs.pck_directory_is_encrypted_or_sparse")
	var file_base: int = bytes.decode_u64(24)
	var directory: int = bytes.decode_u64(32)
	if file_base < 0 or file_base > length or directory < 0 or directory > length - 4:
		return Texts.t("packs.pck_header_offset_is_out_of_bounds")
	var count: int = bytes.decode_u32(directory)
	var cursor: int = directory + 4
	if count * (4 + 1 + ENTRY_METADATA_SIZE) > length - cursor:
		return Texts.t("packs.pck_directory_is_truncated")

	var seen: Dictionary[String, bool] = {}
	for index: int in range(count):
		if length - cursor < 4:
			return Texts.t("packs.pck_directory_is_truncated")
		var path_size: int = bytes.decode_u32(cursor)
		cursor += 4
		if path_size == 0 or path_size > length - cursor - ENTRY_METADATA_SIZE:
			return Texts.t("packs.pck_path_length_is_out_of_bounds")
		var path: String = _read_path(bytes, cursor, path_size)
		if not _allowed_path(path, pack_id):
			return Texts.t("packs.pck_path_not_allowed", {"path": path})
		if seen.has(path):
			return Texts.t("packs.pck_duplicate_path", {"path": path})
		seen[path] = true
		cursor += path_size

		var offset: int = bytes.decode_u64(cursor)
		var size: int = bytes.decode_u64(cursor + 8)
		if offset < 0 or offset > length - file_base or size < 0 or size > length - file_base - offset:
			return Texts.t("packs.pck_file_range", {"path": path})
		if bytes.decode_u32(cursor + 32) & (PACK_FILE_ENCRYPTED | PACK_FILE_REMOVAL | PACK_FILE_DELTA):
			return Texts.t("packs.pck_file_type", {"path": path})
		if path == CLASS_CACHE and _has_pack_class(bytes, file_base + offset, size):
			return Texts.t("packs.pck_class_cache_contains_a_pack_class")
		cursor += ENTRY_METADATA_SIZE
	return ""


static func _read_path(bytes: PackedByteArray, cursor: int, path_size: int) -> String:
	var end: int = cursor + path_size
	# Godot pads directory paths with zero bytes.
	while end > cursor and bytes[end - 1] == 0:
		end -= 1
	var raw: PackedByteArray = bytes.slice(cursor, end)
	if raw.has(0):
		return ""
	var path: String = raw.get_string_from_utf8()
	if path.to_utf8_buffer() != raw:
		return ""
	return "res://" + path.trim_prefix("res://")


static func is_pack_path(path: String, pack_id: String) -> bool:
	return path.begins_with("res://packs/%s/" % pack_id) and _has_clean_segments(path)


static func _has_clean_segments(path: String) -> bool:
	var segments: PackedStringArray = path.trim_prefix("res://").split("/")
	return not ("" in segments or "." in segments or ".." in segments or "\\" in path)


static func _allowed_path(path: String, pack_id: String) -> bool:
	if not _has_clean_segments(path):
		return false
	var segments: PackedStringArray = path.trim_prefix("res://").split("/")
	var filename: String = segments[-1].to_lower()
	if filename == "extension_list.cfg" or filename.get_extension() in NATIVE_EXTENSIONS:
		return false
	return (path.begins_with("res://packs/%s/" % pack_id)
			or (path.begins_with("res://.godot/imported/") and segments.size() == 3)
			or path.begins_with("res://.godot/exported/")
			or path in IGNORED_FILES)


static func _has_pack_class(bytes: PackedByteArray, start: int, size: int) -> bool:
	var marker: PackedByteArray = "res://packs/".to_ascii_buffer()
	var end: int = start + size - marker.size()
	for offset: int in range(start, end + 1):
		if bytes[offset] == marker[0] and bytes.slice(offset, offset + marker.size()) == marker:
			return true
	return false
