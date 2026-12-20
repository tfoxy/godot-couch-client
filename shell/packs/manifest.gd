extends RefCounted
## Validates the signed envelope without deciding which publishers to trust.

const SettingsSchema = preload("res://shell/packs/settings_schema.gd")
const PckCheck = preload("res://shell/packs/pck_check.gd")

# The envelope keeps format 2. The signed inner manifest may be format 2 or 3; format 3 only adds settings
# metadata and presets, validated by SettingsSchema.
const FORMAT: int = 2
const INNER_FORMATS: Array[int] = [2, 3]
const MAX_PACK_SIZE: int = 268435456
const NEWER_APP: String = "This host needs a newer app"
const UNSUPPORTED_API: String = "unsupported coreApi range"
const PUBLIC_KEY_START: String = "-----BEGIN PUBLIC KEY-----"
const PUBLIC_KEY_END: String = "-----END PUBLIC KEY-----"
const RSA_OID: String = "2a864886f70d010101"
const INNER_KEYS: Array[String] = [
	"format", "game", "packId", "packVersion", "sha256", "size", "entry",
	"coreApi", "renderStream", "settings", "publisher",
]
const INNER_KEYS_3: Array[String] = [
	"format", "game", "packId", "packVersion", "sha256", "size", "entry",
	"coreApi", "renderStream", "settings", "presets", "publisher",
]


# The shell passes the inclusive range of coreApi versions it implements. A pack runs at the highest
# version both ranges share; a disjoint range is refused with the direction the player needs to move.
static func verify(envelope_bytes: PackedByteArray, api_min: int, api_max: int) -> Dictionary:
	var outer: Variant = _parse_json(envelope_bytes)
	if not outer is Dictionary:
		return {"error": "invalid manifest envelope JSON"}
	if outer.has("format") and not _is_format(outer["format"]):
		return {"error": NEWER_APP}
	if not _has_keys(outer, ["format", "manifest", "signature", "publicKeyPem"]):
		return {"error": "invalid manifest envelope fields"}
	for field: String in ["manifest", "signature", "publicKeyPem"]:
		if not outer[field] is String:
			return {"error": "invalid manifest envelope fields"}

	var inner_bytes: PackedByteArray = _decode_base64(outer["manifest"])
	var signature: PackedByteArray = _decode_base64(outer["signature"])
	var pem: String = outer["publicKeyPem"]
	var der: PackedByteArray = _pem_der(pem)
	if not _has_rsa_minimum(der):
		return {"error": "publisher key must be RSA with at least 3072 bits"}
	var key := CryptoKey.new()
	if key.load_from_string(pem.strip_edges() + "\n", true) != OK:
		return {"error": "invalid publisher public key"}
	if inner_bytes.is_empty() or signature.is_empty() or not Crypto.new().verify(
			HashingContext.HASH_SHA256, sha256(inner_bytes), signature, key):
		return {"error": "invalid manifest signature"}

	var inner: Variant = _parse_json(inner_bytes)
	if not inner is Dictionary:
		return {"error": "invalid signed manifest JSON"}
	if inner.has("format") and not _is_inner_format(inner["format"]):
		return {"error": NEWER_APP}
	var error: String = _validate_inner(inner, api_min, api_max)
	if error == UNSUPPORTED_API:
		var too_new: bool = inner["coreApi"]["min"] > api_max
		return {"error": error, "core_api_direction": "too_new" if too_new else "too_old"}
	if not error.is_empty():
		return {"error": error}
	return {
		"manifest": inner, "inner_bytes": inner_bytes, "fingerprint": sha256(der).hex_encode(),
		"core_api": mini(int(inner["coreApi"]["max"]), api_max),
	}


static func _validate_inner(inner: Dictionary, api_min: int, api_max: int) -> String:
	var format: int = int(inner.get("format", 0))
	if not _has_keys(inner, INNER_KEYS_3 if format == 3 else INNER_KEYS):
		return "invalid signed manifest fields"
	if not _short_string(inner["game"]) or not _short_string(inner["packVersion"]):
		return "invalid game or pack version"
	if not _matches(inner["packId"], "[a-z0-9][a-z0-9-]{0,31}"):
		return "invalid pack ID"
	if not _matches(inner["sha256"], "[0-9a-f]{64}"):
		return "invalid pack sha256"
	if not _is_integer(inner["size"]) or inner["size"] < 1 or inner["size"] > MAX_PACK_SIZE:
		return "invalid pack size"
	var entry: Variant = inner["entry"]
	if not entry is String or not PckCheck.is_pack_path(entry, inner["packId"]) \
			or not entry.ends_with(".tscn"):
		return "entry scene is outside the pack prefix or is not a .tscn"
	var api: Variant = inner["coreApi"]
	if not api is Dictionary or not _has_keys(api, ["min", "max"]) \
			or not _is_integer(api["min"]) or not _is_integer(api["max"]) or api["min"] > api["max"]:
		return "invalid coreApi range"
	if api["min"] > api_max or api["max"] < api_min:
		return UNSUPPORTED_API
	if not inner["renderStream"] is Array:
		return "invalid renderStream array"
	for protocol: Variant in inner["renderStream"]:
		if not protocol is String:
			return "invalid renderStream array"
	if not SettingsSchema.valid_settings(inner["settings"], format):
		return "invalid manifest settings"
	if format == 3 and not SettingsSchema.valid_presets(inner["presets"], inner["settings"]):
		return "invalid manifest presets"
	var publisher: Variant = inner["publisher"]
	if not publisher is Dictionary or not _has_keys(publisher, ["id", "name"]) \
			or not _matches(publisher["id"], "[a-z0-9][a-z0-9-]{0,63}") \
			or not _short_string(publisher["name"]):
		return "invalid publisher"
	return ""


static func _parse_json(bytes: PackedByteArray) -> Variant:
	var source: String = bytes.get_string_from_utf8()
	if source.to_utf8_buffer() != bytes:
		return null
	var parser := JSON.new()
	return parser.data if parser.parse(source) == OK else null


static func _has_keys(object: Dictionary, keys: Array[String]) -> bool:
	return object.size() == keys.size() and object.has_all(keys)


static func _short_string(value: Variant) -> bool:
	return value is String and value.length() >= 1 and value.length() <= 64


static func _matches(value: Variant, pattern: String) -> bool:
	return value is String and RegEx.create_from_string("\\A" + pattern + "\\z").search(value) != null


static func _is_format(value: Variant) -> bool:
	return _is_integer(value) and value == FORMAT


static func _is_inner_format(value: Variant) -> bool:
	return _is_integer(value) and int(value) in INNER_FORMATS


static func _is_integer(value: Variant) -> bool:
	return value is int or (value is float and is_finite(value) and value == floor(value))


static func _decode_base64(value: String) -> PackedByteArray:
	var bytes: PackedByteArray = Marshalls.base64_to_raw(value)
	return bytes if Marshalls.raw_to_base64(bytes) == value else PackedByteArray()


static func sha256(bytes: PackedByteArray) -> PackedByteArray:
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():
		hash.update(bytes)
	return hash.finish()


static func _pem_der(pem: String) -> PackedByteArray:
	var lines: PackedStringArray = pem.strip_edges().split("\n")
	if lines.size() < 3 or lines[0].strip_edges() != PUBLIC_KEY_START \
			or lines[-1].strip_edges() != PUBLIC_KEY_END:
		return PackedByteArray()
	var body := ""
	for index: int in range(1, lines.size() - 1):
		body += lines[index].strip_edges()
	return _decode_base64(body)


static func _has_rsa_minimum(der: PackedByteArray) -> bool:
	# CryptoKey does not expose modulus length. Read the SPKI algorithm OID and
	# the embedded RSAPublicKey modulus. Godot loads and verifies the key itself.
	var spki: Vector2i = _der_item(der, 0, der.size(), 0x30)
	if spki.y != der.size():
		return false
	var algorithm: Vector2i = _der_item(der, spki.x, spki.y, 0x30)
	var oid: Vector2i = _der_item(der, algorithm.x, algorithm.y, 0x06)
	if oid.x < 0 or der.slice(oid.x, oid.y).hex_encode() != RSA_OID:
		return false
	var key_bits: Vector2i = _der_item(der, algorithm.y, spki.y, 0x03)
	if key_bits.x < 0 or key_bits.x >= key_bits.y or key_bits.y != spki.y or der[key_bits.x] != 0:
		return false
	var rsa: Vector2i = _der_item(der, key_bits.x + 1, key_bits.y, 0x30)
	if rsa.y != key_bits.y:
		return false
	var modulus: Vector2i = _der_item(der, rsa.x, rsa.y, 0x02)
	if modulus.x < 0 or modulus.x == modulus.y or der[modulus.x] >= 128:
		return false
	var start: int = modulus.x
	while start < modulus.y and der[start] == 0:
		start += 1
	var octets: int = modulus.y - start
	return octets > 384 or (octets == 384 and der[start] >= 128)


# Returns the content range of a definite-length DER item, or (-1, -1).
static func _der_item(bytes: PackedByteArray, offset: int, end: int, tag: int) -> Vector2i:
	if offset < 0 or end - offset < 2 or bytes[offset] != tag:
		return Vector2i(-1, -1)
	var length: int = bytes[offset + 1]
	offset += 2
	if length >= 128:
		var octets: int = length & 127
		if octets == 0 or octets > 4 or octets > end - offset or bytes[offset] == 0:
			return Vector2i(-1, -1)
		length = 0
		for index: int in range(octets):
			length = (length << 8) | bytes[offset + index]
		offset += octets
		if length < 128:
			return Vector2i(-1, -1)
	if length > end - offset:
		return Vector2i(-1, -1)
	return Vector2i(offset, offset + length)
