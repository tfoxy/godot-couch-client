extends "res://shell/render_stream/render_stream_view.gd"
## The control descriptor binds this receiver to one presentation.

var expected_presentation: Vector2i
var presentation_changed := false


func _begin_session(accepted: Dictionary) -> bool:
	# Inspect the validated declaration before a replacement can clear the last
	# picture. The receiver's fitted SubViewport can exclude the host's bars.
	if accepted.errors.is_empty() and accepted.kind == "session":
		var meta: Dictionary = accepted.record.meta
		var size: Array = meta.viewport.presentation_size
		var previous: Variant = _report.get("session_id")
		if Vector2i(size[0], size[1]) != expected_presentation or (previous != null and previous != meta.session_id):
			presentation_changed = true
			_quit(EXIT_OK)
			return false
	return super(accepted)
