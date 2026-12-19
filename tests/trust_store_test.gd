extends SceneTree

const TrustStore = preload("res://shell/trust/trust_store.gd")
const KEY: String = "%064d" % 1
const CHANGED: String = "%064d" % 2
const DEBUG_KEY: String = "%064d" % 3
const REVOKED: String = "%064d" % 4
const PUBLISHER: String = "Example Publishing"
const ORIGIN: String = "http://127.0.0.1:8765"
const PATH: String = "user://trust.json"
const INVALID_LISTS: String = "invalid built-in publisher trust lists"
const RELEASE_ID: String = "couch-coop"
const RELEASE_KEY: String = "0b0f60b95894a082d7cdacaa496e74bc192c4a053c1fce1cd95fb66b2d9f4218"

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	var builtin := TrustStore.new()
	_check("committed trust lists have valid schemas",
		builtin.decide("trust-test-unknown", PUBLISHER, KEY)["reason"] != INVALID_LISTS)
	_check("built-in pin accepts the release publisher key without asking",
		_decision(builtin, RELEASE_ID, RELEASE_KEY, "accept"))
	_check("built-in pin refuses the release publisher with another key",
		_decision(builtin, RELEASE_ID, KEY, "refuse", "Publisher key does not match"))
	_check("an unpinned similar ID still needs first-use approval",
		_decision(builtin, "couch-coop-dev", RELEASE_KEY, "ask"))

	var pins := _json({"publishers": {
		"pinned": {"name": PUBLISHER, "fingerprints": [KEY, REVOKED]},
	}})
	var revocations := _json({"fingerprints": [REVOKED, DEBUG_KEY]})
	var store := TrustStore.new(pins, revocations)
	_check("new publisher asks", _decision(store, "new", KEY, "ask"))
	_check("pin accepts matching key", _decision(store, "pinned", KEY, "accept"))
	_check("pin refuses different key", _decision(store, "pinned", CHANGED, "refuse",
		"Publisher key does not match"))
	_check("revoked key wins over matching pin", _decision(store, "pinned", REVOKED, "refuse",
		"This publisher's key was revoked"))
	_check("debug argument cannot override revocation", _decision(store, "new", DEBUG_KEY, "refuse",
		"This publisher's key was revoked"))

	var test_dev := TrustStore.new(pins, _json({"fingerprints": []}))
	_check("debug argument accepts matching key under any new ID",
		_decision(test_dev, "new", DEBUG_KEY, "accept") and _decision(test_dev, "other", DEBUG_KEY, "accept"))
	_check("debug argument cannot override pin", _decision(test_dev, "pinned", DEBUG_KEY, "refuse",
		"Publisher key does not match"))
	_check("debug argument writes nothing", not FileAccess.file_exists(PATH) and test_dev.approvals().is_empty())

	_check("valid approval is saved", store.approve("approved", PUBLISHER, KEY, ORIGIN) == OK)
	store = TrustStore.new(pins, revocations)
	_check("approved key is accepted after reload", _decision(store, "approved", KEY, "accept"))
	var approved_dev := TrustStore.new(pins, _json({"fingerprints": []}))
	_check("debug argument preserves previous approval", _decision(approved_dev, "approved", DEBUG_KEY, "refuse",
		"Publisher key changed since you approved it"))
	_check("changed key is refused", _decision(store, "approved", CHANGED, "refuse",
		"Publisher key changed since you approved it"))
	var approvals: Array[Dictionary] = store.approvals()
	_check("approval preserves id, name, key, time and origin", approvals.size() == 1
		and approvals[0].get("id") == "approved" and approvals[0].get("name") == PUBLISHER
		and approvals[0].get("fingerprint") == KEY and approvals[0].get("origin") == ORIGIN
		and approvals[0].get("approved_unix", 0) > 0)

	_check("set up previously approved revoked and pinned IDs", store.approve("revoked", PUBLISHER, REVOKED, ORIGIN) == OK
		and store.approve("pinned", PUBLISHER, CHANGED, ORIGIN) == OK)
	_check("revocation wins over stored approval", _decision(store, "revoked", REVOKED, "refuse",
		"This publisher's key was revoked"))
	_check("pin ignores a different stored approval", _decision(store, "pinned", KEY, "accept")
		and _decision(store, "pinned", CHANGED, "refuse", "Publisher key does not match"))
	_check("forget persists and asks again", store.forget("approved") == OK
		and _decision(store, "approved", KEY, "ask")
		and _decision(TrustStore.new(pins, revocations), "approved", KEY, "ask"))
	_check("successful atomic writes leave no temporary file", _only_trust_file())

	var file := FileAccess.open(PATH, FileAccess.WRITE)
	file.store_string("{broken")
	file.close()
	store = TrustStore.new(pins, revocations)
	_check("corrupt file loads as empty", store.approvals().is_empty() and _decision(store, "approved", KEY, "ask"))
	_check("next approval replaces corrupt file", store.approve("approved", PUBLISHER, KEY, ORIGIN) == OK
		and _decision(TrustStore.new(pins, revocations), "approved", KEY, "accept") and _only_trust_file())

	file = FileAccess.open(PATH, FileAccess.WRITE)
	file.store_buffer(PackedByteArray([0xff]))
	file.close()
	_check("invalid UTF-8 loads as empty", TrustStore.new(pins, revocations).approvals().is_empty())

	DirAccess.remove_absolute(PATH)
	DirAccess.make_dir_absolute(PATH)
	_check("failed rename leaves old state and removes the temporary file",
		store.approve("new", PUBLISHER, KEY, ORIGIN) != OK and _decision(store, "new", KEY, "ask")
		and DirAccess.get_files_at("user://").is_empty())

	DirAccess.remove_absolute(PATH)

	var bad_pins := TrustStore.new(_json({"publishers": []}), revocations)
	var bad_revocations := TrustStore.new(pins, _json({"fingerprints": ["broken"]}))
	_check("malformed built-in schemas refuse pack trust", _decision(bad_pins, "new", KEY, "refuse", INVALID_LISTS)
		and _decision(bad_revocations, "new", KEY, "refuse", INVALID_LISTS))
	print("Godot trust store cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _json(data: Dictionary) -> JSON:
	var resource := JSON.new()
	resource.data = data
	return resource


func _decision(store: TrustStore, id: String, key: String, verdict: String, reason: String = "") -> bool:
	var decision: Dictionary = store.decide(id, PUBLISHER, key)
	if decision != {"verdict": verdict, "reason": reason}:
		print("Expected %s (%s) for %s, got %s" % [verdict, reason, id, decision])
		return false
	return true


func _only_trust_file() -> bool:
	return DirAccess.get_files_at("user://") == PackedStringArray(["trust.json"])


func _check(name: String, passed: bool) -> void:
	if passed:
		_passed += 1
		print("PASS  " + name)
	else:
		_failed += 1
		print("FAIL  " + name)
