extends SceneTree
## Replays `docs/vectors/net/announce.json` through the client's message codec.

const HostMessages = preload("res://shell/net/host_messages.gd")

var passed := 0
var failed := 0


func _initialize() -> void:
	var vectors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://announce.json"))
	for section: String in ["announcements", "trouble", "replies"]:
		check(not (vectors[section] as Dictionary).is_empty(), section + " has cases")

	var announcements: Dictionary = vectors.announcements
	for label: String in announcements:
		var case: Dictionary = announcements[label]
		var bytes: PackedByteArray = str(case.text).to_utf8_buffer()
		compare(HostMessages.decode_announcement(bytes, case.from), case.expected, "announcement: " + label)

	var trouble: Dictionary = vectors.trouble
	for label: String in trouble:
		var case: Dictionary = trouble[label]
		var bytes: PackedByteArray = str(case.text).to_utf8_buffer()
		compare(HostMessages.decode_trouble(bytes), case.expected, "trouble: " + label)
		if case.expected is Dictionary:
			var expected: Dictionary = case.expected
			check(HostMessages.encode_trouble(expected.id, int(expected.port), expected.code) == bytes,
				"trouble bytes: " + label)

	var replies: Dictionary = vectors.replies
	for label: String in replies:
		var case: Dictionary = replies[label]
		var bytes: PackedByteArray = str(case.text).to_utf8_buffer()
		compare(HostMessages.decode_reply(bytes), case.expected, "reply: " + label)

	var id := "0123456789abcdef0123456789abcdef"
	for bad: Array in [["", 13337, "timeout"], [id.to_upper(), 13337, "timeout"], [id, 0, "timeout"],
			[id, 65536, "timeout"], [id, 13337, "unreachable"]]:
		check(HostMessages.encode_trouble(bad[0], bad[1], bad[2]).is_empty(), "no message for " + str(bad))

	print("Discovery messages: %d passed, %d failed, 0 skipped" % [passed, failed])
	quit(0 if failed == 0 else 1)


## `expected` is null for a refused message.
func compare(actual: Dictionary, expected: Variant, label: String) -> void:
	var wanted: Dictionary = {}
	if expected is Dictionary:
		wanted = (expected as Dictionary).duplicate()
		# The vectors' numbers parse as floats.
		wanted.port = int(wanted.port)
	check(actual == wanted, "%s: got %s" % [label, actual])


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)
