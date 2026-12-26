extends RefCounted
## Values the host is still to receive, kept until the player has control of it,
## and which of the player's changes in the panel the host has yet to answer.

var _values := {}
var _changed := {}
# The keys of each settings event, oldest first.
var _unanswered: Array[Array] = []


func hold(values: Dictionary) -> void:
	_values.merge(values, true)


## The player's change in the panel. A value the player changes meanwhile replaces the held one.
func change(values: Dictionary) -> void:
	for key: String in values:
		_changed[key] = true
		if _values.has(key):
			_values[key] = values[key]


## What is held, once.
func take() -> Dictionary:
	var values := _values
	_values = {}
	return values


## A settings event left with these values.
func sent(values: Dictionary) -> void:
	_unanswered.append(values.keys())


## A record of the host. It answers the oldest event of which it carries every
## key and calls none chosen, unless it tells everything unasked. Returns the chosen
## keys that count, or null without a list: the player's change in the panel is newer than one that has yet to reach
## the host.
func record(values: Dictionary, chosen: Variant = null, everything := false) -> Variant:
	var counted: Variant = null
	if chosen != null:
		counted = chosen.filter(func(key: String) -> bool: return not _on_its_way(key))
	if everything:
		return counted
	for i in _unanswered.size():
		if _unanswered[i].all(func(key: String) -> bool:
				return values.has(key) and (chosen == null or key not in chosen)):
			_unanswered.remove_at(i)
			break
	return counted


## The player chose these in the picture: what was held for them gives way.
func drop(keys: Array) -> void:
	for key: String in keys:
		_values.erase(key)


## Access is lost: the host answers nothing it was sent.
func lost() -> void:
	_unanswered.clear()


func _on_its_way(key: String) -> bool:
	return _changed.has(key) and (_values.has(key)
			or _unanswered.any(func(event: Array) -> bool: return key in event))
