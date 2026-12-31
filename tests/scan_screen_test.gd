extends SceneTree
## The picture's mapping, the name lookup, and the scan screen on the hosts screen with a fake
## camera whose frames hold the decoder's QR fixtures.
##
## With `-- --shots` it saves screenshots instead, and needs a renderer.

const HostsScene = preload("res://shell/ui/hosts_screen.tscn")
const HostsScreen = preload("res://shell/ui/hosts_screen.gd")
const ScanScene = preload("res://shell/ui/scan_screen.tscn")
const ScanScreen = preload("res://shell/ui/scan_screen.gd")
const Preview = preload("res://shell/scan/preview.gd")
const Resolver = preload("res://shell/scan/resolver.gd")
const Camera = preload("res://shell/scan/camera.gd")
const PlayerSettings = preload("res://shell/storage/player_settings.gd")
const SavedHosts = preload("res://shell/net/saved_hosts.gd")
const CameraTest = preload("res://scan_camera_test.gd")

## The texts of the fixtures.
const ADDRESS := "http://192.168.1.5:13337"
const DEADLINE_MSEC := 10000
## Longer than the decoder takes for one frame.
const DECODE_SECONDS := 1.0
const NOT_A_LINK := "This isn’t a game code / Scan the code shown on the game’s screen."
const NOT_FOUND := "Can't find that computer / Check that this phone is on the same Wi-\u2060Fi as the game."
const WRONG := "Living room"
const OTHER_WRONG := "https://example.com/menu"
const NAMED := "http://pc.local:13337/"


class FixtureDevice extends CameraTest.FakeDevice:
	## The fixture in front of the camera; "" for a plain picture.
	var code := ""
	## A camera photo of a code, shown instead on a dark surround.
	var photo := ""

	func luma_image() -> Image:
		var frame := size()
		var image := Image.create_empty(frame.x, frame.y, false, Image.FORMAT_R8)
		if not photo.is_empty():
			image.fill(Color8(20, 0, 0))
			var picture := _pgm("res://fixtures/qr/%s.pgm" % photo)
			image.blit_rect(picture, Rect2i(Vector2i.ZERO, picture.get_size()),
					(frame - picture.get_size()) / 2)
			return image
		image.fill(Color8(220, 0, 0))
		if code.is_empty():
			return image
		var rows := FileAccess.get_file_as_string("res://fixtures/qr/%s.txt" % code).split("\n", false)
		var module := 8
		var corner := (frame - Vector2i.ONE * rows.size() * module) / 2
		for y in rows.size():
			for x in rows.size():
				if rows[y][x] == "1":
					image.fill_rect(Rect2i(corner + Vector2i(x, y) * module, Vector2i(module, module)),
							Color8(30, 0, 0))
		return image

	## A binary greymap with a header of three lines.
	func _pgm(path: String) -> Image:
		var file := FileAccess.open(path, FileAccess.READ)
		file.get_line()
		var sides := file.get_line().split(" ")
		file.get_line()
		var width := int(sides[0])
		var height := int(sides[1])
		return Image.create_from_data(width, height, false, Image.FORMAT_R8,
				file.get_buffer(width * height))


## The engine's resolver queue. An erased slot is taken again at once, and the thread stores its
## reply in any slot that waits, whatever name the slot holds by then.
class FakeQueue:
	## {status, address} of each slot, empty while the slot is free.
	var slots: Array[Dictionary] = []
	var names: Array[String] = []
	var erased := 0

	func queue(host: String) -> int:
		names.append(host)
		var item := slots.find({})
		if item < 0:
			item = slots.size()
			slots.append({})
		slots[item] = {"status": IP.RESOLVER_STATUS_WAITING, "address": ""}
		return item

	func erase(item: int) -> void:
		slots[item] = {}
		erased += 1

	## A reply of the thread for the slot it was working on; -1 for every slot.
	func reply(status: IP.ResolverStatus, address: String, item := -1) -> void:
		for index in slots.size():
			if (item < 0 or index == item) and slots[index].get("status") == IP.RESOLVER_STATUS_WAITING:
				slots[index] = {"status": status, "address": address}


class FakeResolver extends Resolver:
	## Shared by the resolvers of one test, as the engine's is.
	var engine := FakeQueue.new()

	## The engine's reply to the name being looked up.
	func reply(status: IP.ResolverStatus, address: String) -> void:
		if running:
			engine.reply(status, address, _item)

	func _queue(host: String) -> int:
		return engine.queue(host)

	func _status(item: int) -> IP.ResolverStatus:
		return engine.slots[item].status

	func _address(item: int) -> String:
		return engine.slots[item].address

	func _erase(item: int) -> void:
		engine.erase(item)


var passed := 0
var failed := 0
var chosen: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	if value:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


func run() -> void:
	if "--shots" in OS.get_cmdline_user_args():
		await shots()
		return
	check_unused()
	check_mapping()
	check_resolver()
	check_late_replies()
	await check_offered()
	await check_accept()
	await check_listed()
	await check_photo()
	await check_reject()
	await check_warning()
	await check_warning_layout()
	await check_names()
	await check_refused_name()
	await check_denied()
	await check_ways_out()
	await check_panel()
	await check_pause()
	await check_address_box()
	print("Scan screen: %d passed, %d failed" % [passed, failed])
	quit(0 if failed == 0 else 1)


## A scene loaded and freed without entering the tree, as a check of an export does, leaves no
## node behind.
func check_unused() -> void:
	for scene: PackedScene in [HostsScene, ScanScene]:
		var before := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		var unused := scene.instantiate()
		# The list of hosts on the network is not what is checked here.
		if unused is HostsScreen:
			(unused as HostsScreen)._discovery.free()
		unused.free()
		var left := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - before
		check(left == 0, "%s leaves %d nodes" % [scene.resource_path, left])


## A square in the camera's picture stays a square on screen, its up side up, and the picture
## covers the screen without being stretched.
func check_mapping() -> void:
	# [sensor angle, screen rotation, the direction in the camera's picture that is up].
	var cases: Array = [
		[90, 0, Vector2.LEFT], [90, 90, Vector2.UP], [90, 180, Vector2.RIGHT], [90, 270, Vector2.DOWN],
		[270, 0, Vector2.RIGHT], [270, 90, Vector2.DOWN], [270, 180, Vector2.LEFT], [270, 270, Vector2.UP],
	]
	var image := Vector2(1280, 720)
	for entry: Array in cases:
		# What a back camera's feed reports, with and without the flip a feed starts with.
		var angle := deg_to_rad(posmod(entry[0] - entry[1], 360))
		for base: Transform2D in [Transform2D(), Transform2D(Vector2(1, 0), Vector2(0, -1), Vector2(0, 1))]:
			for area: Vector2 in [Vector2(1080, 2400), Vector2(2400, 1080), Vector2(1280, 720)]:
				var at := "sensor %d screen %d %s" % [entry[0], entry[1], area]
				var placed := Preview.picture_mapping(image, area, base.rotated(angle))
				var up: Vector2 = entry[2]
				var on_screen := placed.basis_xform(up)
				var aside := placed.basis_xform(Vector2(-up.y, up.x))
				check(on_screen.normalized().is_equal_approx(Vector2.UP), "%s: upright %s" % [at, on_screen])
				check(aside.normalized().is_equal_approx(Vector2.RIGHT), "%s: not mirrored" % at)
				check(is_equal_approx(on_screen.length(), aside.length()), "%s: a square stays square" % at)
				var bounds: Rect2 = placed * Rect2(Vector2.ZERO, image)
				check(bounds.grow(0.01).encloses(Rect2(Vector2.ZERO, area)), "%s: covers %s" % [at, bounds])
				check(is_equal_approx(bounds.size.x, area.x) or is_equal_approx(bounds.size.y, area.y),
						"%s: no more than needed" % at)
				check(bounds.get_center().is_equal_approx(area / 2), "%s: centred" % at)
	check(Preview.picture_mapping(Vector2.ZERO, Vector2(100, 100), Transform2D()) == Transform2D.IDENTITY,
			"no picture yet")


## A resolver on an engine of its own, and the origins it gives.
func lookups(origins: Array[String]) -> FakeResolver:
	Resolver._abandoned.clear()
	var resolver := FakeResolver.new()
	resolver.finished.connect(func(origin: String) -> void: origins.append(origin))
	return resolver


func check_resolver() -> void:
	var origins: Array[String] = []
	var resolver := lookups(origins)
	resolver.start("pc.local", 13337)
	resolver.advance(Resolver.SECONDS - 0.1)
	check(resolver.running and origins.is_empty(), "waits up to the limit")
	resolver.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	resolver.advance(0.01)
	check(origins == ["http://192.168.1.7:13337"] and resolver.engine.erased == 1, "found: %s" % str(origins))

	for wrong: Array in [[IP.RESOLVER_STATUS_ERROR, ""], [IP.RESOLVER_STATUS_DONE, ""],
			[IP.RESOLVER_STATUS_DONE, "8.8.8.8"], [IP.RESOLVER_STATUS_DONE, "fe80::1"]]:
		origins.clear()
		resolver.start("pc.local", 13337)
		resolver.reply(wrong[0], wrong[1])
		resolver.advance(0.1)
		check(origins == [""], "refused %s: %s" % [wrong, origins])

	origins.clear()
	var erased := resolver.engine.erased
	resolver.start("pc.local", 13337)
	resolver.advance(Resolver.SECONDS)
	check(origins == [""] and not resolver.running, "gives up after the limit")
	check(resolver.engine.erased == erased, "a slot still waiting is not erased after the limit")
	origins.clear()
	resolver.start("other.local", 13337)
	resolver.cancel()
	check(resolver.engine.erased == erased, "nor after a cancel")
	resolver.engine.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	resolver.advance(1.0)
	check(origins.is_empty(), "cancelled")
	resolver.start("third.local", 13337)
	check(resolver.engine.erased == erased + 2, "freed once the engine is done: %d" % resolver.engine.erased)
	resolver.free()


## A lookup given up is still the engine's work: its late reply must not answer another name.
func check_late_replies() -> void:
	var origins: Array[String] = []
	for way: String in ["another name", "cancel", "timeout"]:
		for late: Array in [[IP.RESOLVER_STATUS_DONE, "192.168.1.65"], [IP.RESOLVER_STATUS_ERROR, ""]]:
			var at := "%s, then %s" % [way, late]
			var resolver := lookups(origins)
			resolver.start("a.local", 13337)
			if way == "cancel":
				resolver.cancel()
			elif way == "timeout":
				resolver.advance(Resolver.SECONDS)
			origins.clear()
			resolver.start("b.local", 8000)
			# The thread finishes the first name, which it took up in the first slot.
			resolver.engine.reply(late[0], late[1], 0)
			resolver.advance(0.1)
			check(resolver.running and origins.is_empty(), "%s: not the second name's reply: %s" % [at, origins])
			resolver.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
			resolver.advance(0.1)
			check(origins == ["http://192.168.1.7:8000"], "%s: its own reply: %s" % [at, origins])
			resolver.free()

	# The scanner and the address box each have one, and either can go first.
	origins.clear()
	var second := lookups(origins)
	var first := FakeResolver.new()
	first.engine = second.engine
	root.add_child(first)
	first.start("a.local", 13337)
	root.remove_child(first)
	first.free()
	second.start("b.local", 8000)
	second.engine.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.65", 0)
	second.advance(0.1)
	check(second.running and origins.is_empty(), "another resolver's late reply: %s" % str(origins))
	second.free()

	# A code that stays in view adds nothing to the engine's queue.
	origins.clear()
	var resolver := lookups(origins)
	for index in 3:
		resolver.start("a.local", 13337)
		resolver.advance(Resolver.SECONDS)
	resolver.start("a.local", 13337)
	resolver.cancel()
	var other := FakeResolver.new()
	other.engine = resolver.engine
	other.finished.connect(func(origin: String) -> void: origins.append(origin))
	origins.clear()
	other.start("a.local", 8000)
	check(resolver.engine.names == ["a.local"], "queued once: %s" % str(resolver.engine.names))
	other.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	other.advance(0.1)
	check(origins == ["http://192.168.1.7:8000"], "taken over: %s" % str(origins))
	# A reply that came while no one waited is dropped, and the name is asked again.
	origins.clear()
	resolver.start("a.local", 13337)
	resolver.cancel()
	resolver.engine.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.65")
	resolver.start("a.local", 13337)
	resolver.advance(0.1)
	check(resolver.running and origins.is_empty() and resolver.engine.names.size() == 3,
			"asked again: %s %s" % [origins, resolver.engine.names])
	other.free()
	resolver.free()


## A hosts screen as a phone starts it, with a fake camera.
func setup(granted := true, present := true) -> Array:
	chosen.clear()
	Resolver._abandoned.clear()
	var screen := HostsScene.instantiate() as HostsScreen
	var scanner := screen.get_node("ScanScreen") as ScanScreen
	var device := FixtureDevice.new()
	device.granted = granted
	device.list = CameraTest.FORMATS.duplicate(true)
	scanner.camera.device = device
	scanner.resolver.free()
	scanner.resolver = FakeResolver.new()
	screen.resolver.free()
	screen.resolver = FakeResolver.new()
	(screen.resolver as FakeResolver).engine = (scanner.resolver as FakeResolver).engine
	screen.layered = true
	screen.mobile_controls = true
	screen.settings = PlayerSettings.new()
	screen.saved_hosts = SavedHosts.new(true)
	screen._discovery.targets = []
	screen.host_selected.connect(func(origin: String, _name: String) -> void: chosen.append(origin))
	root.add_child(screen)
	# Time passes only through step().
	for node: Node in [scanner, scanner.camera, scanner.resolver, screen.resolver]:
		node.set_process(false)
	if present:
		screen.present("")
		await process_frame
	return [screen, scanner, device]


## One frame of the scanner: the camera opens, delivers and is read.
func step(scanner: ScanScreen, device: FixtureDevice, delta := 0.2) -> void:
	scanner.camera.advance(delta)
	device.deliver()
	scanner.resolver.advance(delta)
	scanner.advance(delta)


## Frames until the condition holds. The decoder runs on its own thread.
func until(scanner: ScanScreen, device: FixtureDevice, done: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while not done.call() and Time.get_ticks_msec() < deadline:
		step(scanner, device)
		await create_timer(0.02).timeout
	return done.call()


func scan(screen: HostsScreen) -> void:
	(screen.get_node("%ScanCode") as Button).pressed.emit()


func notice(scanner: ScanScreen) -> String:
	return (scanner.get_node("%Notice") as Label).text


func warning(scanner: ScanScreen) -> Control:
	return scanner.get_node("%Warning") as Control


## The warning's two lines, or "" while none shows.
func warned(scanner: ScanScreen) -> String:
	if not warning(scanner).is_visible_in_tree():
		return ""
	return "%s / %s" % [(scanner.get_node("%WarningTitle") as Label).text,
			(scanner.get_node("%WarningAdvice") as Label).text]


## Time on the scanner's own clock, with a code read five times a second if one is given.
func pass_time(scanner: ScanScreen, seconds: float, text := "") -> void:
	for index in roundi(seconds * 10):
		if not text.is_empty() and index % 2 == 0:
			scanner._read(text)
		scanner.resolver.advance(0.1)
		scanner.advance(0.1)


func closed(scanner: ScanScreen, device: FixtureDevice) -> bool:
	return not scanner.visible and not device.active and scanner.camera.state == Camera.State.CLOSED \
			and not scanner.resolver.running


func check_offered() -> void:
	var made: Array = await setup(false)
	var screen: HostsScreen = made[0]
	var device: FixtureDevice = made[2]
	var button := screen.get_node("%ScanCode") as Button
	check(button.visible and button.theme_type_variation == &"CouchMainButton", "the main button")
	check((screen.get_node("%Connect") as Button).theme_type_variation == &"", "only one main button")
	check(root.gui_get_focus_owner() == button, "first focus with no host: %s" % root.gui_get_focus_owner())
	check(device.requests == 0, "no permission asked before the button")
	screen.present("Connection cancelled")
	check(root.gui_get_focus_owner() == button, "keeps the focus after a message")
	screen.saved_hosts.remember(ADDRESS, "Den")
	screen.present("")
	check(root.gui_get_focus_owner() != button, "a listed host has the first focus")
	screen.saved_hosts.forget(ADDRESS)
	screen.free()

	made = await setup(true, false)
	screen = made[0]
	device = made[2]
	device.present = false
	screen.present("")
	await process_frame
	check(not (screen.get_node("%ScanCode") as Button).visible, "no button without a camera")
	check((screen.get_node("%Connect") as Button).theme_type_variation == &"CouchMainButton",
			"Connect is the main button then")
	check(root.gui_get_focus_owner() == screen.get_node("%Connect"), "and has the focus")
	screen.free()


func check_accept() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	scan(screen)
	check(scanner.visible and device.requests == 1, "the button asks and shows the scanner")
	check(root.gui_get_focus_owner() == scanner.get_node("%Cancel"), "Cancel has the focus")
	step(scanner, device)
	step(scanner, device)
	check(device.active and (scanner.get_node("%Picture") as Node2D).visible, "shows the picture")
	device.code = "address"
	check(await until(scanner, device, func() -> bool: return not chosen.is_empty()), "read the code")
	check(chosen == [ADDRESS], "connects to it: %s" % str(chosen))
	check(device.vibrations == 1 and closed(scanner, device), "vibrates once and closes the camera")
	for index in 5:
		step(scanner, device)
	check(chosen.size() == 1, "once")
	screen.free()


## A link's other addresses reach whoever takes the choice, from a code and from the box.
func check_listed() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var lookup := scanner.resolver as FakeResolver
	var offered: Array = []
	screen.host_selected.connect(func(_origin: String, _name: String) -> void:
		offered.append(screen.selected_others.duplicate()))
	var first := "http://10.0.0.3:13337"
	var second := "http://172.16.0.4:13337"

	scan(screen)
	scanner._read("http://192.168.1.5:13337/#a=10.0.0.3,172.16.0.4")
	check(chosen == [ADDRESS] and offered == [[first, second]], "scanned: %s %s" % [chosen, offered])
	check(screen.selected_others.is_empty(), "the list goes with that choice only")

	chosen.clear()
	offered.clear()
	scan(screen)
	scanner._read("http://pc.local:13337/#a=10.0.0.3")
	lookup.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	lookup.advance(0.1)
	check(chosen == ["http://192.168.1.7:13337"] and offered == [[first]],
			"a scanned name keeps it: %s %s" % [chosen, offered])

	chosen.clear()
	offered.clear()
	submit(screen, "http://25.0.0.7:13337/#a=10.0.0.3,172.16.0.4")
	check(chosen == [first] and offered == [[second]], "pasted: %s %s" % [chosen, offered])
	check((screen.get_node("%Address") as LineEdit).text == first, "the refused address is not shown")

	chosen.clear()
	offered.clear()
	submit(screen, "http://100.64.0.1:13337/#a=10.0.0.3,172.16.0.4")
	var vpn := "http://100.64.0.1:13337"
	check(chosen == [vpn] and offered == [[first, second]], "a VPN address goes first: %s %s" % [chosen, offered])

	chosen.clear()
	offered.clear()
	submit(screen, "http://pc.local:13337/#a=10.0.0.3")
	var box := screen.resolver as FakeResolver
	box.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	box.advance(0.1)
	check(chosen == ["http://192.168.1.7:13337"] and offered == [[first]],
			"a pasted name keeps it: %s %s" % [chosen, offered])

	offered.clear()
	submit(screen, "192.168.1.5")
	check(offered == [[]], "a typed address has none: %s" % [offered])
	screen.free()


## A camera's photo of a host's code, from the frame to the chosen host.
func check_photo() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	device.list = [CameraTest.FORMATS[4].duplicate()]
	scan(screen)
	device.photo = "screen"
	check(await until(scanner, device, func() -> bool: return not chosen.is_empty()), "read the photo")
	check(scanner.camera.format == Vector2i(1280, 720), "in a 720p frame: %s" % scanner.camera.format)
	check(chosen == ["http://192.168.0.1:80"] and closed(scanner, device), "connects: %s" % str(chosen))
	screen.free()


func check_reject() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	scan(screen)
	device.code = "second"
	check(await until(scanner, device, func() -> bool: return warned(scanner) == NOT_A_LINK),
			"says that the code is no link")
	check(chosen.is_empty() and scanner.visible and device.active and device.vibrations == 1, "scans on")
	device.code = "address"
	check(await until(scanner, device, func() -> bool: return not chosen.is_empty()), "then reads a link")
	check(chosen == [ADDRESS] and closed(scanner, device), "accepted after a rejection")
	screen.free()


## What the scanner says about a code that is not a join link, and for how long.
func check_warning() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	var accent := scanner.get_theme_color("accent", "Couch")
	var colour := scanner.get_theme_color("all_seats", "Couch")
	opened(screen, scanner, device)
	check(warned(scanner).is_empty() and scanner._outline_colour() == accent, "nothing to warn of yet")

	scanner._read(WRONG)
	check(warned(scanner) == NOT_A_LINK and notice(scanner).is_empty(), "warns: %s" % warned(scanner))
	check(device.vibrations == 1 and scanner._outline_colour() == colour, "vibrates and colours the outline")
	check((scanner.get_node("%HintPanel") as Control).visible, "the hint stays")
	for name: String in ["%WarningTitle", "%WarningAdvice"]:
		var label := scanner.get_node(name) as Label
		check(label.get_theme_font_size("font_size") >= scanner.get_theme_constant("text_l", "Couch"),
				name + " is large")
		check(label.get_theme_color("font_color") == colour, name + " is in the warning colour")
	var panel := warning(scanner).get_theme_stylebox("panel") as StyleBoxFlat
	check(panel.bg_color == scanner.get_theme_color("all_seats_back", "Couch") and panel.shadow_size > 0,
			"a raised panel on the warning ground")

	pass_time(scanner, 2.8, WRONG)
	check(warned(scanner) == NOT_A_LINK, "shows for 3 s")
	pass_time(scanner, 0.4, WRONG)
	check(warned(scanner).is_empty() and scanner._outline_colour() == accent, "then goes")
	pass_time(scanner, 6.0, WRONG)
	check(warned(scanner).is_empty() and device.vibrations == 1, "the code in view does not bring it back")

	pass_time(scanner, 1.6)
	scanner._read(WRONG)
	check(warned(scanner).is_empty(), "not after less than 2 s out of view")
	pass_time(scanner, 2.1)
	scanner._read(WRONG)
	check(warned(scanner) == NOT_A_LINK and device.vibrations == 2, "again after 2 s out of view")

	pass_time(scanner, 2.0, WRONG)
	scanner._read(OTHER_WRONG)
	check(device.vibrations == 3, "another wrong code warns at once")
	pass_time(scanner, 1.9, WRONG)
	check(warned(scanner) == NOT_A_LINK, "and has its own 3 s")
	# Two codes in view, read in turn.
	for index in 20:
		pass_time(scanner, 0.4, WRONG if index % 2 else OTHER_WRONG)
	check(warned(scanner).is_empty() and device.vibrations == 3, "two codes in view do not keep it up")
	scanner._read("A third code")
	check(warned(scanner) == NOT_A_LINK and device.vibrations == 4, "a new one warns while others are known")

	scanner.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(warned(scanner).is_empty(), "a pause drops it")
	scanner.propagate_notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	step(scanner, device)
	step(scanner, device)
	check(device.active and warned(scanner).is_empty() and scanner._outline_colour() == accent,
			"gone on return")

	scanner._read(WRONG)
	(scanner.get_node("%Cancel") as Button).pressed.emit()
	opened(screen, scanner, device)
	check(warned(scanner).is_empty(), "gone when opened again")
	scanner._read(WRONG)
	check(warned(scanner) == NOT_A_LINK, "and said again")
	scanner._read(ADDRESS)
	check(chosen == [ADDRESS] and closed(scanner, device), "a join link wins while it shows")
	screen.free()


## In the middle of the picture, over the outline, at a phone's shapes and while it turns.
func check_warning_layout() -> void:
	var before := root.size
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	root.size = Vector2i(1080, 2400)
	opened(screen, scanner, device)
	scanner._read(WRONG)
	for size: Vector2i in [Vector2i(1080, 2400), Vector2i(2400, 1080), Vector2i(1280, 720)]:
		root.size = size
		device.turn = Transform2D().rotated(PI / 2 if size.y > size.x else 0.0)
		for index in 3:
			await process_frame
		var panel := warning(scanner).get_global_rect()
		var area := (scanner.get_node("%Outline") as Control).get_global_rect()
		check(warned(scanner) == NOT_A_LINK, "%s: still shows" % size)
		check(area.grow(1).encloses(panel), "%s: clear of the hint and buttons: %s in %s" % [size, panel, area])
		check(panel.get_center().distance_to(area.get_center()) <= 2.0, "%s: over the outline" % size)
		check(panel.get_center().distance_to(Vector2(size) / 2) <= size.y * 0.1, "%s: mid picture" % size)
		check(warning(scanner).size.y < warning(scanner).size.x, "%s: compact %s" % [size, warning(scanner).size])
	pass_time(scanner, 3.1)
	check(warned(scanner).is_empty(), "turning does not extend it")
	root.size = before
	screen.free()


## A code that names a local host is looked up before it wins.
func check_names() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	var lookup := scanner.resolver as FakeResolver
	scan(screen)
	step(scanner, device)
	step(scanner, device)
	scanner._read(NAMED)
	check(lookup.engine.names == ["pc.local"] and notice(scanner) == ScanScreen.LOOKING, "looks the name up")
	scanner._read("http://192.168.1.9:13337/")
	scanner._read(WRONG)
	check(chosen.is_empty() and warned(scanner).is_empty(), "the first code wins")
	lookup.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	lookup.advance(0.1)
	check(chosen == ["http://192.168.1.7:13337"] and closed(scanner, device), "connects: %s" % str(chosen))

	chosen.clear()
	scan(screen)
	scanner._read(NAMED)
	(scanner.get_node("%Cancel") as Button).pressed.emit()
	lookup.engine.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	lookup.advance(0.1)
	check(chosen.is_empty() and closed(scanner, device), "leaving drops the lookup")
	screen.free()


## A name that is not found: the warning, while the name is quietly tried again.
func check_refused_name() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	var lookup := scanner.resolver as FakeResolver
	opened(screen, scanner, device)
	scanner._read(NAMED)
	lookup.reply(IP.RESOLVER_STATUS_DONE, "8.8.8.8")
	pass_time(scanner, 0.1)
	check(warned(scanner) == NOT_FOUND and notice(scanner).is_empty() and chosen.is_empty(),
			"a public result is refused: %s" % warned(scanner))
	check(device.vibrations == 1 and scanner._outline_colour() == scanner.get_theme_color("all_seats", "Couch"),
			"vibrates and colours the outline")

	# The retries time out after 3 s, twice within this.
	pass_time(scanner, 4.8, NAMED)
	check(warned(scanner) == NOT_FOUND and notice(scanner).is_empty(), "shows for 5 s")
	pass_time(scanner, 0.4, NAMED)
	check(warned(scanner).is_empty(), "then goes")
	pass_time(scanner, 8.0, NAMED)
	check(warned(scanner).is_empty() and notice(scanner).is_empty() and device.vibrations == 1,
			"the code in view does not bring it back")
	check(lookup.running, "and is still tried")

	pass_time(scanner, 2.1)
	scanner._read(NAMED)
	check(notice(scanner) == ScanScreen.LOOKING, "back after 2 s: looked up anew")
	pass_time(scanner, Resolver.SECONDS + 0.1, NAMED)
	check(warned(scanner) == NOT_FOUND and device.vibrations == 2, "and said again")

	pass_time(scanner, 0.2, NAMED)
	check(lookup.running, "retrying")
	scanner._read(WRONG)
	check(warned(scanner) == NOT_A_LINK and device.vibrations == 3, "a wrong code takes over at once")

	# Another name is looked up, and refused in its turn.
	scanner._read("http://tv.local:13337/")
	check(warned(scanner).is_empty() and notice(scanner) == ScanScreen.LOOKING, "a new name takes over")
	pass_time(scanner, Resolver.SECONDS + 0.1, "http://tv.local:13337/")
	check(warned(scanner) == NOT_FOUND, "refused too")

	pass_time(scanner, 0.2, "http://tv.local:13337/")
	check(lookup.running and warned(scanner) == NOT_FOUND, "retrying under the warning")
	lookup.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	pass_time(scanner, 0.1)
	check(chosen == ["http://192.168.1.7:13337"] and closed(scanner, device), "a retry connects: %s" % str(chosen))

	# Through the decoder: a join link wins while the warning shows and a name is retried.
	chosen.clear()
	opened(screen, scanner, device)
	scanner._read(NAMED)
	pass_time(scanner, Resolver.SECONDS + 0.1)
	scanner._read(NAMED)
	check(lookup.running and warned(scanner) == NOT_FOUND, "warning and retry")
	device.code = "address"
	# The resolver gets no time here, so the retry is still under way when the code is read.
	var deadline := Time.get_ticks_msec() + DEADLINE_MSEC
	while chosen.is_empty() and Time.get_ticks_msec() < deadline:
		scanner.camera.advance(0.2)
		device.deliver()
		scanner.advance(0.2)
		await create_timer(0.02).timeout
	check(not chosen.is_empty(), "read during the retry")
	check(chosen == [ADDRESS] and closed(scanner, device), "wins: %s" % str(chosen))
	screen.free()


func check_denied() -> void:
	var made: Array = await setup(false)
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	var settings := scanner.get_node("%OpenSettings") as Button
	scan(screen)
	# The permission dialog takes the focus.
	scanner.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	scanner.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(scanner.camera.state == Camera.State.ASKING, "the dialog does not end the request")
	device.permission_result.emit(false)
	scanner.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	scanner.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	check(notice(scanner) == ScanScreen.DENIED and device.requests == 1, "explains, and does not ask again")
	check(settings.visible and root.gui_get_focus_owner() == settings and not device.active, "offers settings")
	check(not (scanner.get_node("%HintPanel") as Control).visible, "does not say where to point")
	await process_frame
	var column := scanner.get_node("SafeArea/Margin/Column") as Control
	var group := (scanner.get_node("%NoticePanel") as Control).get_global_rect() \
			.merge(settings.get_global_rect())
	check(absf(group.get_center().y - column.get_global_rect().get_center().y) <= 1.0,
			"the message and buttons are in the middle: %s in %s" % [group, column.get_global_rect()])
	settings.pressed.emit()
	check(device.settings_opened == 1, "opens them")
	scanner.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	device.granted = true
	scanner.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	step(scanner, device)
	step(scanner, device)
	check(device.active and not settings.visible and notice(scanner).is_empty(), "allowed meanwhile")
	check((scanner.get_node("%HintPanel") as Control).visible, "says it again")
	await process_frame
	check(settings.get_parent().get_global_rect().end.y >= column.get_global_rect().end.y - 1.0,
			"the buttons are at the bottom again")
	(scanner.get_node("%Cancel") as Button).pressed.emit()
	check(closed(scanner, device), "cancelled")

	device.granted = false
	device.has_settings = false
	scan(screen)
	device.permission_result.emit(false)
	check(not settings.visible, "no button where settings cannot be opened")
	(scanner.get_node("%Cancel") as Button).pressed.emit()
	check(closed(scanner, device) and (screen.get_node("%Address") as LineEdit).is_visible_in_tree(),
			"address entry stays")
	screen.free()

	made = await setup()
	screen = made[0]
	scanner = made[1]
	device = made[2]
	device.has_camera = false
	print("(one camera failure follows)")
	scan(screen)
	check(notice(scanner).begins_with("The camera did not start"), "says that the camera failed")
	screen.free()


func joypad(button: JoyButton, pressed: bool) -> InputEventJoypadButton:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = pressed
	return event


## Opens the scanner until its picture shows.
func opened(screen: HostsScreen, scanner: ScanScreen, device: FixtureDevice) -> void:
	scan(screen)
	step(scanner, device)
	step(scanner, device)
	check(device.active, "open")


func check_panel() -> void:
	var entry := preload("res://shell/session/entry.tscn").instantiate()
	entry.announcements.port = 0
	var screen := entry.get_node("HostsScreen") as HostsScreen
	screen._discovery.targets = []
	var scanner := screen.get_node("ScanScreen") as ScanScreen
	var device := FixtureDevice.new()
	device.granted = true
	device.list = CameraTest.FORMATS.duplicate(true)
	scanner.camera.device = device
	root.add_child(entry)
	opened(screen, scanner, device)
	var settings := scanner.find_child("Settings", true, false) as Button
	settings.grab_focus()
	root.push_input(joypad(JOY_BUTTON_A, true))
	root.push_input(joypad(JOY_BUTTON_A, false))
	var before := scanner._clock
	step(scanner, device)
	check(entry._panel.visible and scanner._clock == before and not scanner.resolver.is_processing(),
		"settings stop scanning and name lookup")
	entry.propagate_notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not entry._panel.visible and scanner.visible and settings.has_focus(),
		"Back closes only the settings and gives the scanner focus")
	entry.propagate_notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(closed(scanner, device) and screen.get_node("%ScanCode").has_focus(), "the next Back closes the scanner")
	entry.free()


func check_ways_out() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	var button := screen.get_node("%ScanCode") as Button
	var area := screen.get_node("SafeArea") as Control

	opened(screen, scanner, device)
	(scanner.get_node("%Cancel") as Button).pressed.emit()
	check(closed(scanner, device) and root.gui_get_focus_owner() == button, "Cancel")

	opened(screen, scanner, device)
	check(area.focus_behavior_recursive == Control.FOCUS_BEHAVIOR_DISABLED, "nothing behind takes focus")
	scanner.propagate_notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(closed(scanner, device) and root.gui_get_focus_owner() == button, "Back")
	check(area.focus_behavior_recursive == Control.FOCUS_BEHAVIOR_INHERITED, "and focus returns")

	opened(screen, scanner, device)
	root.push_input(joypad(JOY_BUTTON_B, true))
	check(closed(scanner, device), "gamepad B")
	root.push_input(joypad(JOY_BUTTON_B, false))

	scan(screen)
	step(scanner, device)
	step(scanner, device)
	root.push_input(joypad(JOY_BUTTON_A, true))
	root.push_input(joypad(JOY_BUTTON_A, false))
	check(closed(scanner, device), "gamepad A on Cancel")

	opened(screen, scanner, device)
	screen.dismiss()
	check(closed(scanner, device) and chosen.is_empty(), "the hosts screen is dismissed")
	screen.present("")

	opened(screen, scanner, device)
	screen.present("The session ended.")
	check(closed(scanner, device), "the hosts screen is presented again")

	opened(screen, scanner, device)
	# A scroll to the focus is still due, as when the camera check swaps the launch scene.
	screen._follow_focus()
	root.remove_child(screen)
	check(not device.active, "the screen leaves the tree")
	await process_frame
	screen.free()


func check_pause() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var scanner: ScanScreen = made[1]
	var device: FixtureDevice = made[2]
	opened(screen, scanner, device)
	for away: int in [Node.NOTIFICATION_APPLICATION_PAUSED, Node.NOTIFICATION_APPLICATION_FOCUS_OUT]:
		var back: int = Node.NOTIFICATION_APPLICATION_RESUMED if away == Node.NOTIFICATION_APPLICATION_PAUSED \
				else Node.NOTIFICATION_APPLICATION_FOCUS_IN
		device.code = "address"
		scanner.propagate_notification(away)
		check(scanner.visible and not device.active and scanner.camera.state == Camera.State.CLOSED,
				"%d closes the camera" % away)
		for index in 5:
			step(scanner, device)
		check(chosen.is_empty() and not device.active, "%d reads nothing meanwhile" % away)
		device.code = ""
		scanner.propagate_notification(back)
		step(scanner, device)
		step(scanner, device)
		check(device.active and (scanner.get_node("%Picture") as Node2D).visible, "%d reopens it" % back)

	# A frame submitted before a pause, and not read before it, chooses nothing after it.
	for away: int in [Node.NOTIFICATION_APPLICATION_PAUSED, Node.NOTIFICATION_APPLICATION_FOCUS_OUT]:
		var back: int = Node.NOTIFICATION_APPLICATION_RESUMED if away == Node.NOTIFICATION_APPLICATION_PAUSED \
				else Node.NOTIFICATION_APPLICATION_FOCUS_IN
		# The decoder is done with the plain pictures, so it takes the next frame.
		await create_timer(DECODE_SECONDS).timeout
		device.code = "address"
		scanner.advance(1.0)
		await create_timer(DECODE_SECONDS).timeout
		scanner.propagate_notification(away)
		device.code = ""
		scanner.propagate_notification(back)
		scanner.advance(0.0)
		check(chosen.is_empty() and scanner.visible, "%d drops a pending result: %s" % [away, chosen])
		if not scanner.visible:
			chosen.clear()
			opened(screen, scanner, device)
			continue
		step(scanner, device)
		step(scanner, device)
		check(device.active and chosen.is_empty(), "%d: nothing until a code shows again" % away)
	device.code = "address"
	check(await until(scanner, device, func() -> bool: return not chosen.is_empty()), "reads after the pause")
	check(closed(scanner, device), "closed after that")
	screen.free()


func submit(screen: HostsScreen, text: String) -> void:
	(screen.get_node("%Address") as LineEdit).text = text
	(screen.get_node("%Connect") as Button).pressed.emit()


func check_address_box() -> void:
	var made: Array = await setup()
	var screen: HostsScreen = made[0]
	var lookup := screen.resolver as FakeResolver
	var status := screen.get_node("%Status") as Label
	submit(screen, "https://site.example/?h=192.168.1.5:13337&f=abc")
	check(chosen == [ADDRESS], "pasted ?h= link: %s" % str(chosen))

	chosen.clear()
	submit(screen, "http://pc.local:13337/")
	check(chosen.is_empty() and status.text == ScanScreen.LOOKING, "looks a pasted name up")
	lookup.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
	lookup.advance(0.1)
	check(chosen == ["http://192.168.1.7:13337"], "connects: %s" % str(chosen))

	for result: Array in [[IP.RESOLVER_STATUS_ERROR, ""], [IP.RESOLVER_STATUS_DONE, "8.8.8.8"],
			[IP.RESOLVER_STATUS_WAITING, ""]]:
		chosen.clear()
		status.text = ""
		submit(screen, "https://site.example/?h=pc.local:13337")
		lookup.reply(result[0], result[1])
		lookup.advance(Resolver.SECONDS)
		check(chosen.is_empty() and status.text == ScanScreen.NOT_FOUND, "refuses %s" % str(result))

	for way: String in ["dismiss", "present", "scan"]:
		chosen.clear()
		submit(screen, "http://pc.local:13337/")
		check(lookup.running, "looking up before " + way)
		if way == "dismiss":
			screen.dismiss()
		elif way == "present":
			screen.present("")
		else:
			scan(screen)
		lookup.engine.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
		lookup.advance(0.1)
		check(chosen.is_empty() and not lookup.running, "%s drops the lookup" % way)
		screen.present("")

	chosen.clear()
	submit(screen, "localhost")
	check(chosen == ["http://127.0.0.1:13337"] and not lookup.running, "localhost needs no lookup: %s" % str(chosen))

	# [text, the name looked up, the origin it becomes]: names that the player types.
	for typed: Array in [["my-pc", "my-pc", "http://192.168.1.7:13337"],
			["http://my-pc:13338", "my-pc", "http://192.168.1.7:13338"],
			["pc.local:13337", "pc.local", "http://192.168.1.7:13337"],
			["https://client.example/#host=my-pc", "my-pc", "http://192.168.1.7:13337"]]:
		chosen.clear()
		status.text = ""
		submit(screen, typed[0])
		check(chosen.is_empty() and status.text == ScanScreen.LOOKING and lookup.engine.names[-1] == typed[1],
				"looks a typed name up: %s" % typed[0])
		lookup.reply(IP.RESOLVER_STATUS_DONE, "192.168.1.7")
		lookup.advance(0.1)
		check(chosen == [typed[2]] and (screen.get_node("%Address") as LineEdit).text == typed[2],
				"asks the host by its address: %s %s" % [typed[0], chosen])

	chosen.clear()
	submit(screen, "my-pc")
	lookup.reply(IP.RESOLVER_STATUS_DONE, "25.0.0.7")
	lookup.advance(0.1)
	check(chosen.is_empty() and status.text == ScanScreen.NOT_FOUND, "a name's address passes the same check")

	chosen.clear()
	status.text = ""
	scan(screen)
	var scanner := screen.get_node("ScanScreen") as ScanScreen
	scanner._read("my-pc")
	var scanned := scanner.resolver as FakeResolver
	check(not scanned.running and chosen.is_empty() and scanner.get_node("%Warning").visible,
			"a code of one word is no game code, and starts no lookup")
	scanner.cancel()

	# [layered, native, text]: read as before, so nothing is looked up or chosen.
	for old: Array in [[true, false, "http://pc.local:13337/"], [true, false, "my-pc"],
			[false, true, "https://site.example/?h=192.168.1.5:13337"]]:
		screen.layered = old[0]
		screen.native = old[1]
		chosen.clear()
		status.text = ""
		submit(screen, old[2])
		check(chosen.is_empty() and not lookup.running and not status.text.is_empty(), "as before: %s" % str(old))
	screen.free()


## The scanner with a picture and with a refused permission, at a phone's sizes.
func shots() -> void:
	DirAccess.make_dir_recursive_absolute("res://shots")
	for size: Vector2i in [Vector2i(1280, 720), Vector2i(2400, 1080), Vector2i(1080, 2400)]:
		root.size = size
		var made: Array = await setup()
		var screen: HostsScreen = made[0]
		var scanner: ScanScreen = made[1]
		var device: FixtureDevice = made[2]
		await shot("hosts-%dx%d" % [size.x, size.y])
		opened(screen, scanner, device)
		# The fake camera has no planes: a test card with a square and its up side stands in.
		device.turn = Transform2D().rotated(PI / 2 if size.y > size.x else 0.0)
		var picture := scanner.get_node("%Picture") as Preview
		var shader := picture.material as ShaderMaterial
		shader.set_shader_parameter(&"luma", card(scanner.camera.format, size.y > size.x))
		var grey := Image.create_empty(4, 4, false, Image.FORMAT_RG8)
		grey.fill(Color(0.5, 0.5, 0))
		shader.set_shader_parameter(&"chroma", ImageTexture.create_from_image(grey))
		picture.fit(Vector2(size), device.turn)
		scanner._warn(ScanScreen.NOT_A_LINK_TITLE, ScanScreen.NOT_A_LINK_ADVICE, ScanScreen.WARNING_SECONDS)
		await shot("scan-%dx%d" % [size.x, size.y])
		scanner._warn(ScanScreen.NOT_FOUND_TITLE, ScanScreen.NOT_FOUND_ADVICE, ScanScreen.NOT_FOUND_SECONDS)
		await shot("notfound-%dx%d" % [size.x, size.y])
		scanner.close()
		device.granted = false
		scan(screen)
		device.permission_result.emit(false)
		await shot("denied-%dx%d" % [size.x, size.y])
		screen.free()
	quit(0)


## A square in the middle with a mark towards the world's up, as the sensor would see it.
func card(format: Vector2i, turned: bool) -> Texture2D:
	var image := Image.create_empty(format.x, format.y, false, Image.FORMAT_R8)
	image.fill(Color8(90, 0, 0))
	var middle := format / 2
	image.fill_rect(Rect2i(middle - Vector2i(100, 100), Vector2i(200, 200)), Color8(230, 0, 0))
	var up := Vector2i(-1, 0) if turned else Vector2i(0, -1)
	image.fill_rect(Rect2i(middle + up * 70 - Vector2i(20, 20), Vector2i(40, 40)), Color8(10, 0, 0))
	return ImageTexture.create_from_image(image)


func shot(name: String) -> void:
	for index in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	check(root.get_texture().get_image().save_png("res://shots/%s.png" % name) == OK, "saved " + name)
