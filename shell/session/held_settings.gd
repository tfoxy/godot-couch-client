extends RefCounted
## Values the host is still to receive, kept until the player has control of it.

var _values := {}


func hold(values: Dictionary) -> void:
	_values.merge(values, true)


## A value the player changes meanwhile replaces the held one.
func change(values: Dictionary) -> void:
	for key: String in values:
		if _values.has(key):
			_values[key] = values[key]


## What is held, once.
func take() -> Dictionary:
	var values := _values
	_values = {}
	return values
