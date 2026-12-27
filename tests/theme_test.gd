extends SceneTree
## The shell theme and icons load in the engine and hold the values of design/tokens.json.
## The staging script copies tokens.json and icons.json to the project root.

const THEME_PATH := "res://shell/ui/theme.tres"
const ICON_PATH := "res://shell/ui/icons/%s.svg"
## Icons are imported four times larger than they are shown, so they stay sharp on a phone.
const ICON_PIXELS := Vector2(80, 80)
const BUTTON_STYLES: Array[String] = ["normal", "hover", "pressed", "focus", "disabled"]
## Each type variation the clients may name, with its base type.
const VARIATIONS: Dictionary[String, String] = {
	"CouchMainButton": "Button",
	"CouchDangerButton": "Button",
	"CouchRailButton": "Button",
	"CouchTabButton": "Button",
	"CouchSegment": "Button",
	"CouchMutedLabel": "Label",
	"CouchHeading": "Label",
	"CouchTitle": "Label",
	"CouchAllSeatsMark": "Label",
	"CouchRow": "PanelContainer",
	"CouchHelpStrip": "PanelContainer",
	"CouchDialog": "PanelContainer",
	"CouchBanner": "Label",
	"CouchHelpText": "RichTextLabel",
	"CouchListRow": "PanelContainer",
	"CouchRail": "PanelContainer",
	"CouchSheet": "PanelContainer",
	"CouchArrowButton": "Button",
	"CouchDisabledSlider": "HSlider",
	"CouchDisabledValue": "Label",
}
## The styles each styled base type must define.
const BASE_STYLES: Dictionary[String, Array] = {
	"LineEdit": ["normal", "read_only", "focus"],
	"HSlider": ["slider", "grabber_area", "grabber_area_highlight"],
	"HScrollBar": ["scroll", "scroll_focus", "grabber", "grabber_highlight", "grabber_pressed"],
	"VScrollBar": ["scroll", "scroll_focus", "grabber", "grabber_highlight", "grabber_pressed"],
	"Panel": ["panel"],
	"PanelContainer": ["panel"],
}

var _passed: int
var _failed: int


func _initialize() -> void:
	var theme: Theme = load(THEME_PATH) as Theme
	_check("theme loads", theme != null)
	if theme != null:
		var tokens: Dictionary = _read_json("res://tokens.json")
		var colors: Dictionary = tokens.get("color", {})
		var sizes: Dictionary = tokens.get("size", {})
		_check_colors(theme, colors)
		_check_sizes(theme, sizes)
		_check_types(theme)
		_check_slider(theme)
		await _check_icon_button(theme)
	var icons: Dictionary = _read_json("res://icons.json")
	_check("icon names", not icons.is_empty())
	for icon: String in icons:
		var texture: Texture2D = load(ICON_PATH % icon) as Texture2D
		_check("icon " + icon, texture != null and texture.get_size() == ICON_PIXELS)
	print("Theme: %d passed, %d failed, 0 skipped" % [_passed, _failed])
	quit(int(_failed != 0))


func _read_json(path: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


func _check_colors(theme: Theme, colors: Dictionary) -> void:
	_check("colour count", not colors.is_empty() and theme.get_color_list("Couch").size() == colors.size())
	for token: String in colors:
		var item: String = token.replace("-", "_")
		var value: String = colors[token]
		var expected: String = value.substr(1) if value.length() == 9 else value.substr(1) + "ff"
		_check("colour " + token, theme.has_color(item, "Couch")
				and theme.get_color(item, "Couch").to_html(true) == expected)


func _check_sizes(theme: Theme, sizes: Dictionary) -> void:
	_check("size count", not sizes.is_empty() and theme.get_constant_list("Couch").size() == sizes.size())
	for token: String in sizes:
		var item: String = token.replace("-", "_")
		var value: Variant = sizes[token]
		var expected: int = 0
		if value is String:
			var percentage: String = value
			expected = percentage.trim_suffix("%").to_int()
		else:
			var number: float = value
			# Theme constants are whole numbers, so a fractional size is stored in tenths.
			if number != floorf(number):
				item += "_tenths"
				number *= 10.0
			expected = roundi(number)
		_check("size " + token, theme.has_constant(item, "Couch") and theme.get_constant(item, "Couch") == expected)


func _check_types(theme: Theme) -> void:
	for variation: String in VARIATIONS:
		var base: String = VARIATIONS[variation]
		_check("variation " + variation, theme.get_type_variation_base(variation) == StringName(base))
		match base:
			"Button":
				_check_styles(theme, variation, BUTTON_STYLES)
			"Label":
				_check("label " + variation, theme.has_color("font_color", variation)
						and theme.has_font_size("font_size", variation))
			"RichTextLabel":
				_check("text " + variation, theme.has_color("default_color", variation)
						and theme.has_font_size("normal_font_size", variation))
			"HSlider":
				_check_styles(theme, variation, ["grabber_area", "grabber_area_highlight"])
			_:
				_check_styles(theme, variation, ["panel"])
	_check_styles(theme, "Button", BUTTON_STYLES)
	_check("label Label", theme.has_color("font_color", "Label") and theme.has_font_size("font_size", "Label"))
	for type: String in BASE_STYLES:
		_check_styles(theme, type, BASE_STYLES[type])
	for icon: String in ["grabber", "grabber_highlight", "grabber_disabled"]:
		_check("HSlider " + icon, theme.has_icon(icon, "HSlider") and theme.get_icon(icon, "HSlider").get_width() > 0)


func _check_slider(theme: Theme) -> void:
	var track: int = theme.get_constant("slider_track", "Couch")
	for style: String in ["slider", "grabber_area"]:
		var thickness: float = theme.get_stylebox(style, "HSlider").get_minimum_size().y
		_check("HSlider %s thickness" % style, is_equal_approx(thickness, track))


## An icon-only button shows its icon at the icon size, so it fits the narrow rail and one row.
func _check_icon_button(theme: Theme) -> void:
	var button: Button = Button.new()
	button.theme = theme
	button.theme_type_variation = &"CouchRailButton"
	button.icon = load(ICON_PATH % "session") as Texture2D
	root.add_child(button)
	# The button reads its theme once it is in the running tree.
	await process_frame
	var needed: Vector2 = button.get_combined_minimum_size()
	print("Icon-only rail button: %d x %d" % [needed.x, needed.y])
	_check("icon button fits the narrow rail", needed.x <= theme.get_constant("rail_narrow", "Couch"))
	_check("icon button fits a row", needed.y <= theme.get_constant("touch", "Couch"))
	# The size the rail's own padding gives: a button that ignored the theme would miss it.
	var icon: int = theme.get_constant("icon", "Couch")
	var padding: Vector2 = Vector2(theme.get_constant("space_2", "Couch"), theme.get_constant("space_3", "Couch"))
	_check("icon button size", needed == Vector2(icon, icon) + 2 * padding)
	button.free()


func _check_styles(theme: Theme, type: String, styles: Array) -> void:
	for style: String in styles:
		_check("%s %s" % [type, style], theme.has_stylebox(style, type))


func _check(name: String, passed: bool) -> void:
	if passed:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL  theme " + name)
