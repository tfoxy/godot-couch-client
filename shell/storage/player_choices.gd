extends RefCounted
## What the player chose, kept on this device for each game, so that it reaches
## any host of that game. Stored values are the player's wishes at the next join:
## only choices go in, never what a host reports.

const AtomicFile = preload("atomic_file.gd")
const JsonDocument = preload("res://shell/net/json_document.gd")
const PATH := "user://choices.json"
const MAX_GAMES := 20
const MAX_VALUES := 64


## The game's stored choices, or null when there are none.
static func load_game(game: String) -> Variant:
	for entry: Dictionary in _read():
		if entry.game == game:
			return entry.values
	return null


## Merges new choices into the game's entry. `known` are the keys of the profile:
## when the entry is full, other keys go first, the longest stored first.
static func remember(game: String, chosen: Dictionary, known: Array) -> void:
	var values := {}
	var stored: Variant = load_game(game)
	if stored != null:
		values = stored
	# A key keeps its place when its value changes, so the order is by first storing.
	values.merge(chosen, true)
	for key: String in values.keys():
		if values.size() <= MAX_VALUES:
			break
		if key not in known:
			values.erase(key)
	# The games, the most recently changed first.
	var entries := _read().filter(func(entry: Dictionary) -> bool: return entry.game != game)
	entries.push_front({"game": game, "values": values})
	# A failed write is silent: the change still acts, it is only not kept.
	AtomicFile.write(PATH, _encode(entries.slice(0, MAX_GAMES)))


## Unreadable or foreign content is nothing stored.
static func _read() -> Array:
	var file := FileAccess.open(PATH, FileAccess.READ)
	if file == null:
		return []
	var data: Variant = JsonDocument.parse(file.get_buffer(file.get_length()))
	if not data is Array or data.size() > MAX_GAMES or not data.all(_is_entry):
		return []
	var games := {}
	for entry: Dictionary in data:
		games[entry.game] = true
	return data if games.size() == data.size() else []


static func _is_entry(entry: Variant) -> bool:
	return entry is Dictionary and entry.get("game") is String and entry.get("values") is Dictionary \
			and entry.values.size() <= MAX_VALUES and entry.values.values().all(_is_value)


static func _is_value(value: Variant) -> bool:
	return value is bool or value is String or (value is float and is_finite(value))


## Written entry by entry to keep the keys in the order they were first stored,
## with every number in full.
static func _encode(entries: Array) -> PackedByteArray:
	var games := PackedStringArray()
	for entry: Dictionary in entries:
		var pairs := PackedStringArray()
		for key: String in entry.values:
			pairs.append("%s:%s" % [_text(key), _text(entry.values[key])])
		games.append('{"game":%s,"values":{%s}}' % [_text(entry.game), ",".join(pairs)])
	return ("[%s]\n" % ",".join(games)).to_utf8_buffer()


static func _text(value: Variant) -> String:
	# Godot's own writer rounds very small numbers to zero.
	return String.num_scientific(value) if value is float else JsonDocument.stringify(value)
