extends SceneTree
## The race of a link's addresses, on loopback listeners and the system's clock. The
## whole of loopback is this machine's, so each listener stands for one address.

const AddressRace = preload("res://net/address_race.gd")

const FIRST := "127.0.0.2"
const SECOND := "127.0.0.3"

var passed := 0
var failed := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, label: String) -> void:
	if ok:
		passed += 1
	else:
		failed += 1
		printerr("FAIL ", label)


## Runs one race between FIRST and SECOND, with a listener on each address in `open`.
func race(open: Array[String], label: String) -> void:
	var servers := {}
	var port := 0
	for address: String in [FIRST, SECOND]:
		var server := TCPServer.new()
		check(server.listen(port, address) == OK, "%s: listens on %s" % [label, address])
		port = server.get_local_port()
		servers[address] = server
		if address not in open:
			server.stop()
	var origins: Array[String] = []
	for address: String in [FIRST, SECOND]:
		origins.append("http://%s:%d" % [address, port])
	var winners: Array[String] = []
	var node := AddressRace.new()
	node.finished.connect(func(origin: String) -> void: winners.append(origin))
	root.add_child(node)
	var started := Time.get_ticks_msec()
	node.begin(origins, started)
	while winners.is_empty() and Time.get_ticks_msec() - started < 5000:
		await process_frame
	var expected := origins[1] if FIRST not in open and SECOND in open else origins[0]
	check(winners == [expected], "%s: %s" % [label, winners])
	check(Time.get_ticks_msec() - started < AddressRace.LIMIT_MS, "%s: without the limit" % label)
	# Nothing was sent, and each connection is closed again.
	for address: String in open:
		var server: TCPServer = servers[address]
		check(server.is_connection_available(), "%s: connected to %s" % [label, address])
		if server.is_connection_available():
			var peer := server.take_connection()
			var deadline := Time.get_ticks_msec() + 2000
			while peer.get_status() == StreamPeerTCP.STATUS_CONNECTED and Time.get_ticks_msec() < deadline:
				await process_frame
				peer.poll()
			check(peer.get_status() != StreamPeerTCP.STATUS_CONNECTED, "%s: closed %s" % [label, address])
		server.stop()
	node.tick()
	check(winners.size() == 1, "%s: one answer" % label)
	node.free()


func run() -> void:
	await race([FIRST, SECOND], "first good")
	await race([SECOND], "first dead")
	await race([], "all dead")
	print("Address race: %d passed, %d failed" % [passed, failed])
	quit(1 if failed else 0)
