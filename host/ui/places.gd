extends RefCounted
## Places for games and forks, easy to find and may change in any version.
## Register before open(). Builders return fresh, unparented Controls owned by the dialog.

var pages: Dictionary = {}
var parts: Dictionary = {}
var networks: Dictionary = {}
var ways: Dictionary = {}


func add_page(id: String, order: int, info: Dictionary, build: Callable = Callable()) -> void:
	var data := info.duplicate(true)
	data["id"] = id
	pages[id] = {"id": id, "order": order, "info": data, "build": build}


func add_card(id: String, order: int, page_id: String, build: Callable) -> void:
	parts[id] = {"id": id, "order": order, "page": page_id, "kind": "card", "build": build}


func add_row(id: String, order: int, page_id: String, build: Callable) -> void:
	parts[id] = {"id": id, "order": order, "page": page_id, "kind": "row", "build": build}


func add_player_row(id: String, order: int, player_id: String, build: Callable) -> void:
	parts[id] = {"id": id, "order": order, "page": "players", "player": player_id, "build": build}


func add_way(id: String, order: int, value: Dictionary) -> void:
	_add_entry(ways, id, order, value)


func add_network(id: String, order: int, value: Dictionary) -> void:
	_add_entry(networks, id, order, value)


func _add_entry(entries: Dictionary, id: String, order: int, value: Dictionary) -> void:
	var data := value.duplicate(true)
	data["id"] = id
	entries[id] = {"id": id, "order": order, "value": data}


static func ordered(entries: Dictionary) -> Array:
	var result := entries.values()
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.order == b.order:
			return a.id < b.id
		return a.order < b.order
	)
	return result


## The consuming snapshot supplies the current values of any registered entry it includes.
## Its other entries keep their relative order. Registration supplies entries absent from it.
func join_entries(section: String, values: Array, internet: bool) -> Array:
	var additions := networks if section == "networks" else ways
	if additions.is_empty():
		if section == "networks" and not internet:
			return values.filter(func(value: Dictionary) -> bool: return value.get("kind", "") != "internet")
		return values
	var entries: Dictionary = additions.duplicate()
	for index in values.size():
		var value: Dictionary = values[index]
		var id: String = value.get("id", "")
		var order: int = additions[id].order if additions.has(id) else index
		entries[id] = {"id": id, "order": order, "value": value}
	var result: Array = []
	for entry in ordered(entries):
		if section == "networks" and not internet and entry.value.get("kind", "") == "internet":
			continue
		result.append(entry.value)
	return result
