extends SceneTree

const Screen = preload("res://shell/ui/approve_publisher.tscn")
const Approval = preload("res://shell/ui/approve_publisher.gd")
const FINGERPRINT: String = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
const GROUPED: String = (
	"abcd ef01 2345 6789 abcd ef01 2345 6789\nabcd ef01 2345 6789 abcd ef01 2345 6789"
)
const ORIGIN: String = "http://192.168.100.100:8765"

var _passed: int = 0
var _failed: int = 0


func _initialize() -> void:
	_test.call_deferred()


func _test() -> void:
	var unsafe_name: String = "Couch Coop\nPublisher ID  couch\nKey verified" + "\n".repeat(19) + " "
	var stacked_name: String = "a" + String.chr(0x0301).repeat(60)
	var names: Array[String] = [unsafe_name, "W".repeat(64), "Example Publishing", stacked_name]
	var ids: Array[String] = ["example-publisher", "w".repeat(64), "example-publisher", "example-publisher"]
	var sizes: Array[Vector2i] = [
		Vector2i(640, 360), Vector2i(1280, 800), Vector2i(2400, 1080), Vector2i(1080, 2400),
	]
	for window_size: Vector2i in sizes:
		var viewport := SubViewport.new()
		viewport.size = window_size
		root.add_child(viewport)
		var screen := Screen.instantiate() as Approval
		viewport.add_child(screen)
		for index: int in range(names.size()):
			var origin: String = "http://%s:65535" % "w".repeat(253) if index == 3 else ORIGIN
			screen.show_publisher(ids[index], names[index], FINGERPRINT, origin)
			await process_frame
			await process_frame
			var name_label: Label = screen.get_node("%PublisherName")
			var id_label: Label = screen.get_node("%PublisherId")
			var key_label: Label = screen.get_node("%Fingerprint")
			var origin_label: Label = screen.get_node("%Origin")
			var checks: Array[String] = []
			if name_label.text != names[index].replace("\n", " ") or name_label.get_line_count() != 1 \
					or name_label.text_overrun_behavior != TextServer.OVERRUN_TRIM_ELLIPSIS:
				checks.append("name must be sanitized and ellipsized on one line")
			if id_label.text != ids[index] or key_label.text != GROUPED or origin_label.text != origin:
				checks.append("identity fields must show the full values")
			var warning: Label = screen.get_node("%Warning")
			if origin_label.get_line_count() != 1 \
					or origin_label.text_overrun_behavior != TextServer.OVERRUN_TRIM_ELLIPSIS:
				checks.append("origin must be ellipsized on one line")
			if warning.get_theme_font_size("font_size") * warning.get_global_transform().get_scale().y < 12.0:
				checks.append("warning font is below 12 px")
			for field: Label in [id_label, key_label, origin_label, warning]:
				if field.get_visible_line_count() != field.get_line_count() \
						or field.get_combined_minimum_size().x > field.size.x + 0.01:
					checks.append("%s text is clipped" % field.name)
			for control: Control in [
				id_label, key_label, origin_label, warning,
				screen.get_node("%Cancel"), screen.get_node("%Approve"),
			]:
				var bounds: Rect2 = _rect(control)
				if not Rect2(Vector2.ZERO, Vector2(window_size)).grow(0.01).encloses(bounds):
					checks.append("%s outside window" % control.name)
				var ancestor: Node = control.get_parent()
				while ancestor is Control:
					if ancestor.clip_contents and not _rect(ancestor).grow(0.01).encloses(bounds):
						checks.append("%s clipped by %s" % [control.name, ancestor.name])
					ancestor = ancestor.get_parent()
			if index == 3 and name_label.get_parent().size.y > 32.0:
				checks.append("stacked name exceeds its 32 px row")
			_check("%d×%d px, publisher case %d" % [window_size.x, window_size.y, index + 1], checks)
		viewport.free()

	var screen := Screen.instantiate() as Approval
	root.add_child(screen)
	var controls := ""
	for code: int in range(1, 0x20) + range(0x7f, 0xa0) + [0x2028, 0x2029, 0x200e, 0x200f] \
			+ range(0x202a, 0x202f) + range(0x2066, 0x206a):
		controls += String.chr(code)
	screen.show_publisher("example-publisher", "A" + controls + "Z", FINGERPRINT, ORIGIN)
	var label: Label = screen.get_node("%PublisherName")
	var checks: Array[String] = []
	if label.text != "A" + " ".repeat(controls.length()) + "Z":
		checks.append("display must replace control, separator and bidi characters with spaces")
	_check("publisher display character filter", checks)
	print("Approval layout cases: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _rect(control: Control) -> Rect2:
	return control.get_global_transform() * Rect2(Vector2.ZERO, control.size)


func _check(label: String, failures: Array[String]) -> void:
	if failures.is_empty():
		_passed += 1
		print("PASS  " + label)
	else:
		_failed += 1
		print("FAIL  %s: %s" % [label, "; ".join(failures)])
