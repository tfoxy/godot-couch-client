extends Node2D
## The camera picture over an area: upright, evenly scaled until it covers the area, the rest
## cropped. It is drawn at the camera's size and placed by picture_mapping().

const Camera = preload("res://shell/scan/camera.gd")

var _image := Vector2.ZERO


## From camera image pixels to the area's coordinates. `turn` is the feed's transform: the
## angle of its x axis, to the nearest quarter, is how far the image turns clockwise to stand
## upright. Its offset and any flip are not used, so the back camera is never mirrored.
static func picture_mapping(image: Vector2, area: Vector2, turn: Transform2D) -> Transform2D:
	if image.x <= 0 or image.y <= 0:
		return Transform2D.IDENTITY
	var quarters := posmod(roundi(turn.x.angle() / (PI / 2)), 4)
	var across: Vector2 = [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP][quarters]
	var down := Vector2(-across.y, across.x)
	var extent := across.abs() * image.x + down.abs() * image.y
	var factor := maxf(area.x / extent.x, area.y / extent.y)
	var origin := (area - (across * image.x + down * image.y) * factor) / 2
	return Transform2D(across * factor, down * factor, origin)


## For an open camera.
func show_camera(camera: Camera) -> void:
	_image = Vector2(camera.format)
	var shader := material as ShaderMaterial
	shader.set_shader_parameter(&"luma", camera.luma_texture())
	shader.set_shader_parameter(&"chroma", camera.chroma_texture())
	queue_redraw()
	show()


## Called every frame: the phone may turn at any time.
func fit(area: Vector2, turn: Transform2D) -> void:
	transform = picture_mapping(_image, area, turn)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, _image), Color.WHITE)
