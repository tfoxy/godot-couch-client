extends Node
## The fork's code of the session tests, which copy it to the app's path.

var calls: Array = []


func view_started(view: Control) -> void:
	calls.append(["started", view.get_instance_id()])


func view_ended(view: Control) -> void:
	calls.append(["ended", view.get_instance_id()])
