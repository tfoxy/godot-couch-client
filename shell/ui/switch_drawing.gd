extends RefCounted
## The switch of the shared design, drawn from the theme's `Couch` values, so that
## the session panel and the Hosts screen show the same one.

## Sharp drawings are rastered at this many times their size, more than any phone scale.
const RASTER := 4.0

var _textures := {}


## The knob's side and the fill show the state; muted colours show that it is disabled.
func texture(of: Control, on: bool, enabled: bool) -> Texture2D:
	var id := "%s %s" % [on, enabled]
	if _textures.has(id):
		return _textures[id]
	var width: float = of.get_theme_constant("switch_width", "Couch")
	var height: float = of.get_theme_constant("switch_height", "Couch")
	var knob: float = of.get_theme_constant("switch_knob", "Couch")
	var line: float = of.get_theme_constant("hairline", "Couch")
	var fill := _hex(of, ("accent" if enabled else "muted") if on else "ground")
	var edge := fill if on else _hex(of, "edge" if enabled else "line")
	var dot := _hex(of, ("on_accent" if enabled else "surface") if on else "muted")
	var svg := ('<svg xmlns="http://www.w3.org/2000/svg" width="%f" height="%f">' % [width, height]
			+ '<rect x="%f" y="%f" width="%f" height="%f" rx="%f" fill="%s" stroke="%s" stroke-width="%f"/>' % [
				line / 2, line / 2, width - line, height - line, (height - line) / 2, fill, edge, line]
			+ '<circle cx="%f" cy="%f" r="%f" fill="%s"/></svg>' % [
				width - height / 2 if on else height / 2, height / 2, knob / 2, dot])
	_textures[id] = raster(svg, Vector2(width, height))
	return _textures[id]


## Shows this switch on an engine button in place of its own, which is small and
## hardly visible when off.
func apply(button: CheckButton) -> void:
	for on: bool in [false, true]:
		for enabled: bool in [false, true]:
			var icon := ("checked" if on else "unchecked") + ("" if enabled else "_disabled")
			var drawing := texture(button, on, enabled)
			button.add_theme_icon_override(icon, drawing)
			button.add_theme_icon_override(icon + "_mirrored", drawing)


## Keep the full tap area, with more of it below the switch than above.
func apply_in_form(button: CheckButton, form: VBoxContainer) -> void:
	apply(button)
	var before := button.get_theme_constant("space_2", "Couch")
	var after := button.get_theme_constant("space_4", "Couch")
	# Godot centres the text within the style margins but the icon within the whole button.
	for state: String in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		var style := button.get_theme_stylebox(state).duplicate() as StyleBox
		style.content_margin_top = before
		style.content_margin_bottom = after
		button.add_theme_stylebox_override(state, style)
	button.add_theme_constant_override("check_v_offset", roundi((before - after) / 2.0))
	form.add_theme_constant_override("separation", 0)


## A drawing of `size_units` with enough pixels to stay sharp when scaled up.
static func raster(svg: String, size_units: Vector2) -> Texture2D:
	var image := Image.new()
	image.load_svg_from_string(svg, RASTER)
	var result := ImageTexture.create_from_image(image)
	result.set_size_override(Vector2i(size_units))
	return result


func _hex(of: Control, name_in_theme: String) -> String:
	return "#" + of.get_theme_color(name_in_theme, "Couch").to_html(false)
