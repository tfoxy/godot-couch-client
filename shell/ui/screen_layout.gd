extends RefCounted

static var _unsafe_characters: RegEx = RegEx.create_from_string(
	r"[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{2028}\x{2029}\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]"
)


static func display_text(value: String) -> String:
	return _unsafe_characters.sub(value, " ", true)


static func safe_rect(screen: Control) -> Rect2:
	var available := Rect2(Vector2.ZERO, screen.size)
	var display_area := Rect2(DisplayServer.get_display_safe_area())
	if display_area.has_area():
		display_area.position -= Vector2(DisplayServer.window_get_position())
		var safe: Rect2 = screen.get_viewport().get_final_transform().affine_inverse() * display_area
		if available.intersects(safe):
			return available.intersection(safe)
	return available


static func fit_phone(screen: Control, area: Control) -> void:
	var available: Rect2 = safe_rect(screen)
	if not available.has_area():
		return
	var layout_scale: float = minf(available.size.x / 440.0, available.size.y / 400.0)
	area.position = available.position
	area.size = available.size / layout_scale
	area.scale = Vector2.ONE * layout_scale
