extends RefCounted

static var _unsafe_characters: RegEx = RegEx.create_from_string(
	r"[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{2028}\x{2029}\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]"
)


## The least units a screen is laid out in, unless it asks for others.
const PHONE := Vector2(440, 400)

## Tests set this to stand in for a display cutout; the app leaves it empty.
static var safe_override := Rect2()


static func display_text(value: String) -> String:
	return _unsafe_characters.sub(value, " ", true)


## The width of the longest part of a label's or button's text that no line may
## break. A control at least this wide wraps between words, never inside one.
static func longest_word(control: Control, text: String) -> float:
	var paragraph := TextParagraph.new()
	paragraph.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND \
			| TextServer.BREAK_TRIM_START_EDGE_SPACES | TextServer.BREAK_TRIM_END_EDGE_SPACES
	# Too narrow for anything, so that the text breaks wherever it may.
	paragraph.width = 1
	paragraph.add_string(text, control.get_theme_font("font"), control.get_theme_font_size("font_size"))
	var widest := 0.0
	for line: int in paragraph.get_line_count():
		widest = maxf(widest, paragraph.get_line_width(line))
	return ceilf(widest)


## The width of the widest of a name's words, where a line may break at a space and nowhere
## else. The engine's line breaking also finds places inside a Japanese or Thai word.
static func longest_spaced_word(control: Control, text: String) -> float:
	var widest := 0.0
	for word: String in text.split(" ", false):
		var line := TextLine.new()
		line.add_string(word, control.get_theme_font("font"), control.get_theme_font_size("font_size"))
		widest = maxf(widest, line.get_line_width())
	return ceilf(widest)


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


static func fit_phone(screen: Control, area: Control, layout_size: Vector2 = PHONE,
		minimum_scale: float = 0.0) -> void:
	var available: Rect2 = safe_rect(screen)
	if not available.has_area():
		return
	_sharpen_text(screen, available.size)
	var layout_scale: float = maxf(minimum_scale, minf(available.size.x / layout_size.x,
		available.size.y / layout_size.y))
	area.position = available.position
	area.size = available.size / layout_scale
	area.scale = Vector2.ONE * layout_scale


## Draws letters at the pixels they cover. The engine otherwise rasters them at their
## unscaled size and stretches the result, because it does not count a control's scale.
## One value serves the window: `CanvasItem.oversampling_with_scale` keeps an old scale
## in controls that were hidden while the window changed size. It does not depend on the
## caller's layout, so that hidden screens cannot change it for the visible one.
static func _sharpen_text(screen: Control, available: Vector2) -> void:
	screen.get_viewport().oversampling_override = minf(available.x / PHONE.x, available.y / PHONE.y)
