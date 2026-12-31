extends RefCounted
## The dialog's colour roles. A look may override a subset of these roles.

const DEFAULTS := {
	"ground": Color("#0c171e"), "surface": Color("#14222a"),
	"raised": Color("#20343d"), "text": Color("#edf4f3"),
	"muted": Color("#b0c2c5"), "accent": Color("#9ce1c7"),
	"on-accent": Color("#0b2219"), "mark": Color("#9ce1c7"),
	"link": Color("#9ce1c7"), "warn": Color("#ffd394"),
	"warn-back": Color("#46381f"), "good": Color("#9ce1c7"),
	"danger": Color("#ffb0a7"), "focus": Color.WHITE,
	"dim": Color("#00000099"),
}


static func resolve(look: Dictionary) -> Dictionary:
	var colours: Dictionary = DEFAULTS.duplicate()
	for role in DEFAULTS:
		if not look.has(role):
			continue
		var value: Variant = look[role]
		if value is Color:
			colours[role] = value
		elif value is String and Color.html_is_valid(value):
			colours[role] = Color(value)
		else:
			push_warning("Host dialog: wrong colour for " + role)
	return colours


## Returns every text pair below 4.5:1, with foreground, background and measured ratio.
## Consumers can exercise their own look with this same function.
static func contrast_failures(look: Dictionary = {}) -> Array[Dictionary]:
	var colours := resolve(look)
	var failures: Array[Dictionary] = []
	for background in ["ground", "surface", "raised", "warn-back"]:
		for foreground in ["text", "muted", "link", "warn", "good", "danger"]:
			_check_pair(colours, foreground, background, failures)
	_check_pair(colours, "on-accent", "accent", failures)
	return failures


static func _check_pair(colours: Dictionary, foreground: String, background: String,
		failures: Array[Dictionary]) -> void:
	var back: Color = colours[background]
	var front: Color = back.blend(colours[foreground])
	var a := _luminance(front)
	var b := _luminance(back)
	var ratio := (maxf(a, b) + 0.05) / (minf(a, b) + 0.05)
	if ratio < 4.5:
		failures.append({"foreground": foreground, "background": background, "ratio": ratio})


static func _luminance(colour: Color) -> float:
	var linear := colour.srgb_to_linear()
	return 0.2126 * linear.r + 0.7152 * linear.g + 0.0722 * linear.b
