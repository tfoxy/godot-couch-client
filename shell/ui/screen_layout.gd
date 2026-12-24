extends RefCounted

static var _unsafe_characters: RegEx = RegEx.create_from_string(
	r"[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{2028}\x{2029}\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]"
)


## Tests set this to stand in for a display cutout; the app leaves it empty.
static var safe_override := Rect2()


static func display_text(value: String) -> String:
	return _unsafe_characters.sub(value, " ", true)


static func safe_rect(screen: Control) -> Rect2:
	var available := Rect2(Vector2.ZERO, screen.size)
	if safe_override.has_area():
		return available.intersection(safe_override)
	var display_area := Rect2(DisplayServer.get_display_safe_area())
	if display_area.has_area():
		display_area.position -= Vector2(DisplayServer.window_get_position())
		var safe: Rect2 = screen.get_viewport().get_final_transform().affine_inverse() * display_area
		if available.intersects(safe):
			return available.intersection(safe)
	return available


static func fit_phone(screen: Control, area: Control, layout_size: Vector2 = Vector2(440, 400),
		minimum_scale: float = 0.0) -> void:
	var available: Rect2 = safe_rect(screen)
	if not available.has_area():
		return
	var layout_scale: float = maxf(minimum_scale, minf(available.size.x / layout_size.x,
		available.size.y / layout_size.y))
	area.position = available.position
	area.size = available.size / layout_scale
	area.scale = Vector2.ONE * layout_scale
