extends Control
## The seven-unit selection stripe clipped to the panel's rounded top corner.

var colour := Color.WHITE
var radius := 0.0


func _draw() -> void:
	if radius <= 0.0:
		draw_rect(Rect2(Vector2.ZERO, size), colour)
		return
	var start := acos(clampf(1.0 - size.x / radius, -1.0, 1.0))
	var points := PackedVector2Array([Vector2(size.x, size.y), Vector2(0, size.y)])
	for index in range(17):
		var angle := start * index / 16.0
		points.append(Vector2(radius * (1.0 - cos(angle)), radius * (1.0 - sin(angle))))
	draw_colored_polygon(points, colour)
