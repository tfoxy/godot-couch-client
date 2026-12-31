extends Node
## Four independent strips for the browser's pixel checks.

var background := Node2D.new()
var figure := ColorRect.new()
var burst: GPUParticles2D
var frame := 0


func _ready() -> void:
	background.add_to_group("scenewire_background_root")
	add_child(background)
	var panel := ColorRect.new()
	panel.size = Vector2(140, 65)
	panel.color = Color.GREEN
	background.add_child(panel)
	figure.size = Vector2(18, 24)
	figure.color = Color.YELLOW
	add_child(figure)

	var image := Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)
	image.fill(Color.WHITE)
	var material := ParticleProcessMaterial.new()
	material.particle_flag_disable_z = true
	material.gravity = Vector3.ZERO
	material.direction = Vector3.RIGHT
	material.spread = 8.0
	material.initial_velocity_min = 120.0
	material.initial_velocity_max = 160.0
	var lasting := GPUParticles2D.new()
	burst = GPUParticles2D.new()
	lasting.position = Vector2(40, 225)
	burst.position = Vector2(40, 315)
	burst.one_shot = true
	burst.emitting = false
	burst.explosiveness = 1.0
	for emitter: GPUParticles2D in [lasting, burst]:
		emitter.local_coords = true
		emitter.use_fixed_seed = true
		emitter.seed = 42
		emitter.amount = 12
		emitter.lifetime = 1.0
		emitter.texture = ImageTexture.create_from_image(image)
		emitter.process_material = material
	burst.amount = 7
	burst.seed = 99
	add_child(lasting)
	add_child(burst)


func _process(_delta: float) -> void:
	frame += 1
	background.position = Vector2((frame * 5) % 490, 10)
	figure.position = Vector2((frame * 7) % 600, 120)
	if not burst.emitting and FileAccess.file_exists("res://fire"):
		DirAccess.remove_absolute("res://fire")
		burst.restart()
	if frame >= 1800:
		get_tree().quit()
