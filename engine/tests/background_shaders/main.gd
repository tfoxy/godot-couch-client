extends Node2D
## One case of ../run-background-shaders.py. Arguments: CASE OUTPUT_DIR DELAY_MS (the worker's delay, 0 when it is off).

const SPEED := 40.0  # Pixels a second, slow enough to stay in the picture.
const GREEN := Color(0, 1, 0)
const BACKGROUND := Color(0.1, 0.1, 0.1)
var failures := 0
var delay := 0.0
var started := 0.0
var salt := 0
var frame_ended := 0.0


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	delay = float(args[2]) / 1000.0
	RenderingServer.set_default_clear_color(BACKGROUND)
	get_tree().process_frame.connect(pace)
	await get_tree().process_frame
	started = now()
	await call(args[0], args[1])
	print("CASE ", args[0], " ", "FAILED" if failures else "passed")
	get_tree().quit(1 if failures else 0)


func now() -> float:
	return Time.get_ticks_usec() / 1e6


## With --fixed-fps the engine does not wait between frames, so its time would run ahead of the clock that the worker
## runs on, and an emitter's life could be over before its shader is ready. No frame is shorter than the time it counts for.
func pace() -> void:
	var left := frame_ended + 1.0 / 60.0 - now()
	if left > 0:
		OS.delay_usec(int(left * 1e6))
	frame_ended = now()


## The engine's own time. With --fixed-fps 60 it does not depend on how fast this machine is.
func engine_time() -> float:
	return Engine.get_process_frames() / 60.0


func check(ok: bool, what: String) -> void:
	print("  ", "ok   " if ok else "FAIL ", what)
	failures += 0 if ok else 1


func picture() -> Image:
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()


func software() -> bool:
	return "llvmpipe" in RenderingServer.get_video_adapter_name()


func is_near(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b) < 0.05


func wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func canvas_material(color: Color) -> ShaderMaterial:
	salt += 1
	var material := ShaderMaterial.new()
	material.shader = Shader.new()
	material.shader.code = "shader_type canvas_item;\nvoid fragment() { COLOR = vec4(%f, %f, %f, 1.0) + vec4(UV, UV) * %d.0e-9; }" % [color.r, color.g, color.b, salt]
	return material


func rect(at: Rect2, material: Material = null, color := Color.WHITE, parent: Node = self) -> ColorRect:
	var r := ColorRect.new()
	r.position = at.position
	r.size = at.size
	r.color = color
	r.material = material
	parent.add_child(r)
	return r


## Particles that leave the emitter to the right at SPEED, all at the start of a cycle.
func emitter(at: Vector2, lifetime: float, one_shot: bool, speed := SPEED) -> GPUParticles2D:
	salt += 1
	var material := ShaderMaterial.new()
	material.shader = Shader.new()
	material.shader.code = """shader_type particles;
void start() { TRANSFORM = EMISSION_TRANSFORM; VELOCITY = vec3(%f, 0.0, 0.0); CUSTOM.x = %d.0; }
void process() { COLOR = vec4(1.0, 0.0, 0.0, 1.0); }""" % [speed, salt]
	var p := GPUParticles2D.new()
	p.process_material = material
	var dot := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	dot.fill(Color.WHITE)
	p.texture = ImageTexture.create_from_image(dot)
	p.amount = 4
	p.lifetime = lifetime
	p.explosiveness = 1.0
	p.one_shot = one_shot
	p.fixed_fps = 60
	p.interpolate = false
	p.position = at
	p.visibility_rect = Rect2(-1000, -100, 2000, 200)
	add_child(p)
	return p


## The leftmost red pixel of a row, or -1.
func red_at(image: Image, y: int) -> int:
	for x in image.get_width():
		var c := image.get_pixel(x, y)
		if c.r > 0.8 and c.g < 0.2 and c.b < 0.2:
			return x
	return -1


## The separate red dots of a row.
func dots(image: Image, y: int) -> int:
	var count := 0
	var inside := false
	for x in image.get_width():
		var c := image.get_pixel(x, y)
		var red := c.r > 0.8 and c.g < 0.2 and c.b < 0.2
		count += int(red and not inside)
		inside = red
	return count


func interface() -> void:
	var box := StyleBoxTexture.new()
	var edge := Image.create(9, 9, false, Image.FORMAT_RGBA8)
	edge.fill(Color.BLUE)
	edge.fill_rect(Rect2i(3, 3, 3, 3), Color.YELLOW)
	box.texture = ImageTexture.create_from_image(edge)
	box.set_texture_margin_all(3)
	var panel := Panel.new()
	panel.add_theme_stylebox_override("panel", box)
	panel.position = Vector2(10, 10)
	panel.size = Vector2(60, 40)
	add_child(panel)
	var polygon := Polygon2D.new()
	polygon.polygon = PackedVector2Array([Vector2(80, 10), Vector2(140, 10), Vector2(110, 60)])
	polygon.color = Color.CYAN
	add_child(polygon)
	var label := Label.new()
	label.text = "TEXT"
	label.position = Vector2(150, 10)
	add_child(label)
	rect(Rect2(220, 10, 40, 40), null, Color.MAGENTA)
	var group := CanvasGroup.new()
	add_child(group)
	rect(Rect2(270, 10, 40, 40), null, Color.ORANGE, group)
	var clip := rect(Rect2(320, 10, 40, 40), null, Color.WHITE)
	clip.clip_children = CanvasItem.CLIP_CHILDREN_ONLY
	rect(Rect2(0, 0, 80, 40), null, Color.PURPLE, clip)


## The interface is there from the first frame, frames go on, and the finished picture is the one of the unchanged engine.
func still(out: String) -> void:
	interface()
	var custom := Vector2i(30, 120)
	rect(Rect2(10, 100, 40, 40), canvas_material(GREEN))
	var frames: Array[float] = []
	var last := now()
	var image: Image
	for i in 10:
		image = await picture()
		frames.append(now() - last)
		last = now()
		if i == 0:
			check(is_near(image.get_pixel(40, 30), Color.YELLOW) and is_near(image.get_pixel(11, 11), Color.BLUE), "nine-patch in the first frame")
			check(is_near(image.get_pixel(110, 20), Color.CYAN), "polygon in the first frame")
			check(is_near(image.get_pixel(240, 30), Color.MAGENTA), "box in the first frame")
			check(is_near(image.get_pixel(290, 30), Color.ORANGE), "group in the first frame")
			check(is_near(image.get_pixel(340, 30), Color.PURPLE), "clipped child in the first frame")
			var ink := 0
			for x in range(150, 200):
				for y in range(10, 36):
					ink += int(image.get_pixel(x, y).r > 0.7)
			check(ink > 30, "text in the first frame (%d pixels)" % ink)
			if delay > 0:
				check(is_near(image.get_pixelv(custom), BACKGROUND), "the item whose shader waits is left out")
	if delay > 0:
		check(frames.slice(1).max() < delay * 0.5, "no frame waited for the worker (longest %d ms)" % (frames.slice(1).max() * 1000))
		# Without reading pictures, until the shader is used: the take-over and the first draw count too.
		var until := now() + delay * 1.5
		last = now()
		var longest := 0.0
		while now() < until:
			await get_tree().process_frame
			longest = maxf(longest, now() - last)
			last = now()
		var limit := delay * 0.5  # A bind that waits for the worker takes all of it.
		check(longest < limit, "no long frame until the shader was in use (longest %d ms)" % (longest * 1000))
	await wait(delay * 2 + 0.7)
	image = await picture()
	check(is_near(image.get_pixelv(custom), GREEN), "the item is drawn when its shader is ready")
	image.save_png(out + "/still-%s.png" % ("on" if delay > 0 else "off"))


## An emitter that waited joins where it would be; one whose life is over never appears.
func particles(_out: String) -> void:
	var birth := engine_time()
	var real_birth := now()
	emitter(Vector2(20, 60), 20.0, true)
	emitter(Vector2(20, 120), 0.2, true)
	emitter(Vector2(20, 180), 1.0, false)
	var restarted := emitter(Vector2(20, 240), 20.0, true)
	var before := emitter(Vector2(20, 300), 20.0, true)
	before.preprocess = 1.0
	var own_look := emitter(Vector2(20, 340), 20.0, true)
	own_look.material = canvas_material(Color.RED)
	var restarted_at := 0.0
	var seen_early := false
	var seen_dead := false
	var first := -1.0
	while now() - real_birth < delay * 9 + 1.5 or engine_time() - birth < 1.5:
		var image := await picture()
		var age := now() - real_birth
		if age > delay * 0.6 and restarted_at == 0.0:
			restarted.restart()
			restarted_at = engine_time()
		if red_at(image, 60) >= 0 and first < 0:
			first = age
		seen_early = seen_early or (red_at(image, 60) >= 0 and age < delay * 0.9)
		seen_dead = seen_dead or red_at(image, 120) >= 0
	var image := await picture()
	var age := engine_time() - birth
	print("  first particle after %.2f s, now %.2f s" % [first, age])
	if delay > 0:
		check(not seen_early, "nothing is drawn while the shader waits")
		check(not seen_dead, "a one-shot whose life is over never appears")
	var tolerance := 6
	var expect := func(y: int, seconds: float, what: String) -> void:
		var x := red_at(image, y)
		check(x >= 0 and absf(x + 4 - 20 - seconds * SPEED) < tolerance, "%s: at %d, expected %d" % [what, x + 4 - 20, seconds * SPEED])
	check(red_at(image, 180) >= 0, "looping emitter is drawn")
	if delay == 0:
		return  # The unchanged engine stops the picture, and its particles with it, for as long as each compile takes.
	expect.call(60, age, "one-shot")
	expect.call(240, engine_time() - restarted_at, "one-shot restarted during the wait")
	expect.call(300, age + 1.0, "one-shot with pre-processing")
	expect.call(340, age, "one-shot whose own canvas shader waited too")


## What happens to an emitter during the wait shows afterwards as if it had not waited.
func changes(_out: String) -> void:
	var birth := engine_time()
	var real_birth := now()
	var stopped := emitter(Vector2(20, 60), 6.0, false)
	stopped.explosiveness = 0.9
	var requested := emitter(Vector2(20, 120), 6.0, false)
	requested.explosiveness = 0.0
	stopped.explosiveness = 0.0
	var advanced := emitter(Vector2(20, 300), 20.0, true)
	var resized := emitter(Vector2(20, 180), 20.0, true)
	var gone := emitter(Vector2(20, 240), 0.2, true)
	gone.preprocess = 0.1
	await wait(delay * 0.5)
	stopped.emitting = false
	requested.request_particles_process(0.0, 0.2)
	advanced.request_particles_process(0.5)
	await wait(delay * 0.2)
	advanced.request_particles_process(0.5)
	resized.amount = 6
	var resized_at := engine_time()
	var seen_gone := false
	while now() - real_birth < delay * 8 + 0.5 or engine_time() - birth < 1.5:
		var image := await picture()
		seen_gone = seen_gone or red_at(image, 240) >= 0
	var image := await picture()
	var tolerance := 6
	check(dots(image, 60) == 1, "an emitter stopped during the wait shows what it had emitted, no more (%d)" % dots(image, 60))
	check(dots(image, 120) == 1, "a residual request ends the emission when it is made (%d)" % dots(image, 120))
	var ahead := red_at(image, 300) + 4 - 20
	check(absf(ahead - (engine_time() - birth + 1.0) * SPEED) < tolerance, "two requests add up: at %d, expected %d" % [ahead, (engine_time() - birth + 1.0) * SPEED])
	check(not seen_gone, "a pre-processed one-shot whose life is over never appears")
	var x := red_at(image, 180) + 4 - 20
	check(absf(x - (engine_time() - resized_at) * SPEED) < tolerance, "a new amount starts over: at %d, expected %d" % [x, (engine_time() - resized_at) * SPEED])


## A pre-process of 400 seconds costs no long frame and ends in the exact state.
func warmup(_out: String) -> void:
	var birth := now()
	var first_frame := Engine.get_process_frames()  # Run with --fixed-fps 60: each frame counts 1/60 s, however long it takes.
	var emitters: Array[GPUParticles2D] = []
	for i in 6:
		var p := emitter(Vector2(20, 60 + i * 40), 3.0, false)
		p.preprocess = 400.0
		p.amount = 200
		emitters.append(p)
	var last := now()
	var longest := 0.0
	var frames := 0
	var shown := false
	while now() - birth < delay * 8 + 1.0 or (not shown and now() - birth < 20.0):
		if frames % 10 == 9 and now() - birth > delay * 8 + 0.5:
			var now_shown := await picture()
			shown = range(6).all(func(i: int) -> bool: return red_at(now_shown, 60 + i * 40) >= 0)
		await get_tree().process_frame
		if now() - birth > delay * 7:
			longest = maxf(longest, now() - last)
		last = now()
		frames += 1
	print("  first: %d frames, longest %d ms" % [frames, longest * 1000])
	if delay > 0 and not software():  # A software driver compiles again at the first draw.
		check(longest < 0.3, "no long frame while they warm up (%d ms)" % (longest * 1000))
	var image := await picture()
	var expected := fposmod(400.0 + (Engine.get_process_frames() - first_frame) / 60.0, 3.0) * SPEED
	for i in 6:
		var x := red_at(image, 60 + i * 40) + 4 - 20
		var off := absf(fposmod(x - expected + 1.5 * SPEED, 3.0 * SPEED) - 1.5 * SPEED)
		if delay > 0:
			check(off < 6, "emitter %d: at %d, expected %d" % [i, x, expected])


## Emitters whose frames add many steps are still done in the end, at a low frame rate too.
func slow(_out: String) -> void:
	for fps: int in [30, 12]:
		Engine.max_fps = fps
		var birth := now()
		var emitters: Array[GPUParticles2D] = []
		var seen := {}
		for i in 6:
			var p := emitter(Vector2(20, 60 + i * 40), 2.0, false)
			p.preprocess = 1.0
			p.fixed_fps = 60
			p.speed_scale = 2.0
			p.amount = 300  # With a costly shader, so that the time for all emitters is used up.
			p.process_material.shader.code = p.process_material.shader.code.replace("void process() {", "void process() { float q = 0.0; for (int k = 0; k < 250; k++) { q += sin(q + float(k) * TIME); } CUSTOM.z = q;")
			emitters.append(p)
		while now() - birth < 20.0 and seen.size() < 6:
			var image := await picture()
			for i in 6:
				if not seen.has(i) and red_at(image, 60 + i * 40) >= 0:
					seen[i] = now() - birth
		check(seen.size() == 6, "%d pictures a second: %d of 6 emitters appeared, after %s" % [fps, seen.size(), seen.values().map(func(t: float) -> String: return "%.1f s" % t)])
		for p in emitters:
			p.free()


## A canvas shader does not wait for the particle programs that were asked for before it.
func order(_out: String) -> void:
	var rows := [60, 120, 180]
	for y: int in rows:
		emitter(Vector2(20, y), 60.0, true)
	for i in 3:
		await picture()  # The emitters are processed, and so their programs asked for.
	var asked := now()
	rect(Rect2(10, 300, 40, 40), canvas_material(GREEN))
	var item := -1.0
	var emitters := -1.0
	var before_item := -1  # Emitters that were drawn when the item first was.
	while (item < 0 or emitters < 0) and now() - asked < delay * 10 + 5.0:
		var image := await picture()
		var drawn := rows.filter(func(y: int) -> bool: return red_at(image, y) >= 0).size()
		if item < 0 and is_near(image.get_pixel(30, 320), GREEN):
			item = now() - asked
			before_item = drawn
		if emitters < 0 and drawn == rows.size():
			emitters = now() - asked
	print("  first: item after %.2f s with %d of 3 emitters drawn, all emitters after %.2f s" % [item, before_item, emitters])
	check(before_item >= 0 and before_item < 3 and emitters >= 0, "the item is drawn while particle programs still compile")
	check(item >= 0 and item < delay * 2, "the item waits for no particle program (%.2f s, one compile %.2f s)" % [item, delay])


## Two item requests about 300 ms apart extend the gap before particles compile.
## On a mixed-cache start only the first process program has new code.
func wave(_out: String, mixed := false) -> void:
	emitter(Vector2(20, 60), 60.0, true, SPEED + (1.0 if mixed else 0.0))
	rect(Rect2(10, 260, 40, 40), canvas_material(GREEN))
	await picture()
	await wait(0.3)
	emitter(Vector2(20, 120), 60.0, true)
	rect(Rect2(70, 260, 40, 40), canvas_material(GREEN))
	var until := now() + 5.0
	var image := await picture()
	while (red_at(image, 60) < 0 or red_at(image, 120) < 0 or not is_near(image.get_pixel(90, 280), GREEN)) and now() < until:
		image = await picture()
	check(red_at(image, 60) >= 0 and red_at(image, 120) >= 0 and is_near(image.get_pixel(90, 280), GREEN), "both emitters and the second item are drawn")


func mixed_cache(out: String) -> void:
	await wave(out, true)


## Quit after asking for a particle program but before the gap has elapsed.
func quit_held(_out: String) -> void:
	var birth := now()
	emitter(Vector2(20, 60), 60.0, true)
	await get_tree().process_frame
	await get_tree().process_frame
	check(now() - birth < 0.2, "quit before the particle compile is due")
	print("  quit at %.6f" % Time.get_unix_time_from_system())


## A shader changed during its compile is drawn with the new code, never with the old.
func stale(_out: String) -> void:
	var item := rect(Rect2(10, 100, 40, 40), canvas_material(Color.RED))
	await wait(delay * 0.5)
	var shader: Shader = item.material.shader
	shader.code = canvas_material(GREEN).shader.code
	var seen_old := false
	while now() - started < delay * 4 + 1.0:
		seen_old = seen_old or is_near((await picture()).get_pixel(30, 120), Color.RED)
	check(not seen_old, "the abandoned program is never drawn")
	check(is_near((await picture()).get_pixel(30, 120), GREEN), "the new program is drawn")


## A picture that is drawn once, or never cleared, is complete.
func once(_out: String) -> void:
	var kept := SubViewport.new()
	kept.size = Vector2i(40, 40)
	kept.render_target_clear_mode = SubViewport.CLEAR_MODE_ONCE
	kept.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	rect(Rect2(0, 0, 40, 40), canvas_material(GREEN), Color.WHITE, kept)
	add_child(kept)
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	check(is_near(kept.get_texture().get_image().get_pixel(20, 20), GREEN), "drawn always and never cleared: complete at once")
	for never_clear: bool in [false, true]:
		var view := SubViewport.new()
		view.size = Vector2i(40, 40)
		view.transparent_bg = true
		var glass := canvas_material(GREEN)
		glass.shader.code = glass.shader.code.replace(", 1.0) +", ", 0.5) +")
		rect(Rect2(0, 0, 40, 40), glass, Color.WHITE, view)
		if never_clear:
			view.render_target_clear_mode = SubViewport.CLEAR_MODE_ONCE
		view.render_target_update_mode = SubViewport.UPDATE_ONCE
		add_child(view)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		await wait(delay * 2 + 0.2)
		var c := view.get_texture().get_image().get_pixel(20, 20)
		check(absf(c.a - 0.5) < 0.02 and c.g > 0.45, "drawn once%s: %s" % [", cleared once" if never_clear else "", c])


## Frees, changes and restarts while the worker compiles, then quits in the middle.
func churn(_out: String) -> void:
	seed(7)
	var alive: Array[CanvasItem] = []
	for i in 200:
		var item: CanvasItem
		if i % 2:
			item = rect(Rect2(randi() % 600, randi() % 300, 20, 20), canvas_material(GREEN))
		else:
			item = emitter(Vector2(randi() % 600, randi() % 300), 0.5, i % 4 == 0)
		alive.append(item)
		if randi() % 3 == 0:
			await get_tree().process_frame
		var other: CanvasItem = alive[randi() % alive.size()]
		match randi() % 5:
			0:
				alive.erase(other)
				other.free()
			1:
				var shader: Shader = (other.process_material if other is GPUParticles2D else other.material).shader
				shader.code += "\n// %d\nfloat f%d(float x) { return x; }" % [i, i]
			2:
				if other is GPUParticles2D:
					other.restart()
			3:
				other.visible = not other.visible
	check(true, "200 rounds")
	rect(Rect2(0, 0, 30, 30), canvas_material(GREEN))
	await get_tree().process_frame
	await get_tree().process_frame
