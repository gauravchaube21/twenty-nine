extends SceneTree

const Net = preload("res://net/net.gd")
const Wire = preload("res://net/protocol.gd")
const Host = preload("res://net/session_host.gd")
const Guest = preload("res://net/session_guest.gd")
const Local = preload("res://net/transport_local.gd")
const TCP = preload("res://net/transport_tcp.gd")
const Relay = preload("res://net/transport_relay.gd")
const Peer = preload("res://net/session_peer.gd")
const Discovery = preload("res://net/transport_discovery.gd")
const Game = preload("res://core/game.gd")
const AI = preload("res://core/ai.gd")


class AuditedLocal extends Local:
	var audit: Callable
	var partition: Dictionary = {}

	func send(peer: int, message: Dictionary) -> bool:
		audit.call(peer, message)
		return super.send(peer, message)

	func _receive_payload(peer: int, bytes: PackedByteArray, stamp: int) -> void:
		if not partition.get("cut", false) or Wire.decode(bytes).get("type") != "session_query":
			super._receive_payload(peer, bytes, stamp)


class AuditedTCP extends TCP:
	var audit: Callable
	var partition: Dictionary = {}

	func send(peer: int, message: Dictionary) -> bool:
		audit.call(peer, message)
		return super.send(peer, message)

	func _receive_payload(peer: int, bytes: PackedByteArray, stamp: int) -> void:
		if not partition.get("cut", false) or Wire.decode(bytes).get("type") != "session_query":
			super._receive_payload(peer, bytes, stamp)


class AuditedGuest extends Guest:
	var make_listener: Callable

	func _prepare_standby() -> void:
		if not _leaving and _standby_listener == null:
			_standby_listener = make_listener.call()
		super._prepare_standby()


var now := 0
var failed := false
var tcp := false
var context := ""
var address := ""
var rng := RandomNumberGenerator.new()
var host: Host
var retired: Host
var clients: Array[Guest] = []
var notices: Array = []
var redirects: Dictionary = {}
var successor: Guest
var next_listener: Local
var before_handoff: Dictionary
var watcher: Guest
var audited := 0
var udp_bound := false
var broadcast_delivered := false
var limited_delivered := false
var hidden_sevenths := 0
var promotions := 0
var sudden_promotions := 0
var old_host: Host
var old_guest: Guest
var host_suspended := false
var split_host: Host
var switches: Dictionary = {}
var coverage: Dictionary = {}
var deck := Game.deck()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if "--relay" in OS.get_cmdline_user_args():
		rng.seed = 503214
		_relay_run()
		return
	if not Net.available():
		printerr("Run with --net-test after --")
		quit(2)
		return
	rng.seed = 503214
	address = Net.local_address()
	var args := OS.get_cmdline_user_args()
	var broadcast := Discovery.subnet_broadcast(address)
	if "--address" in args and args.find("--address") + 1 < args.size():
		address = args[args.find("--address") + 1]
		broadcast = Discovery.subnet_broadcast(address)
	if "--broadcast" in args and args.find("--broadcast") + 1 < args.size():
		broadcast = args[args.find("--broadcast") + 1]
	_check(Net.private_ipv4(address), "TCP simulation requires a private IPv4 interface")
	_check(Net.decode_code(Net.join_code(address, 65535)) == {"address": address, "port": 65535},
		"join code did not round-trip")
	_check(not Net.private_ipv4("127.0.0.1") and not Net.private_ipv4("172.15.0.1")
		and not Net.private_ipv4("172.32.0.1") and not Net.private_ipv4("10.00.0.1")
		and Net.decode_code("ZZZZZZZZZZ").is_empty(), "nonprivate or noncanonical endpoint accepted")
	_check(TCP.new().listen("0.0.0.0", 0) == ERR_INVALID_PARAMETER
		and TCP.new().connect_to("localhost", 1) == ERR_INVALID_PARAMETER, "TCP accepted an unrestricted endpoint")
	for interface: String in ["rmnet_data0", "ccmni0", "pdp_ip0", "wwan0", "tun0", "tap0",
			"wg0", "tailscale0", "ipsec0", "ppp0", "veth0", "docker0"]:
		_check(Net._network_kind(interface).is_empty(), "excluded interface classified as LAN")
	if not failed:
		_discovery(broadcast)
	for mode: bool in [false, true]:
		tcp = mode
		for count in range(2, 5):
			if failed:
				break
			context = "%s/%d players" % ["TCP" if tcp else "local", count]
			_match(count)
			_cleanup()
		if not failed:
			context = "%s/split" % ("TCP" if tcp else "local")
			_network_split()
			_cleanup()
	_check(promotions == 6 and sudden_promotions == 6 and hidden_sevenths > 0,
		"missing host change or hidden seventh coverage")
	if not failed:
		print("Network simulation passed: 6 complete matches, %d player frames, %d planned and %d sudden host changes." % [
			audited, promotions, sudden_promotions,
		])
		print("Coverage ", coverage)
	if "--require-broadcast" in args and not broadcast_delivered:
		context = "discovery"
		_check(false, "directed UDP broadcast was required but did not arrive" if udp_bound
			else "directed UDP broadcast was required but UDP port 29290 could not bind")
	quit(1 if failed else 0)


func _check(condition: bool, message: String) -> void:
	if not condition and not failed:
		failed = true
		printerr("Network simulation failed (%s): %s" % [context, message])


func _hit(key: String) -> void:
	coverage[key] = coverage.get(key, 0) + 1


func _listener() -> Local:
	if not tcp:
		var local := AuditedLocal.new()
		local.audit = _audit
		return local
	var link := AuditedTCP.new()
	link.audit = _audit
	_check(link.listen(address) == OK and link.port > 0, "TCP listener did not start")
	return link


func _remote() -> Local:
	if not tcp:
		return host.transport.attach_local()
	var link := TCP.new()
	_check(link.connect_to(address, host.transport.port) == OK, "TCP connect failed")
	return link


func _udp_beacon(scanner: Discovery, destination: String, port: int) -> bool:
	var sender := PacketPeerUDP.new()
	if sender.bind(0, address) != OK:
		return false
	sender.set_broadcast_enabled(true)
	var sent := sender.set_dest_address(destination, Discovery.DISCOVERY_PORT) == OK \
		and sender.put_packet(Wire.encode({"name": "Twenty-Nine", "port": port})) == OK
	var key := "%s:%d" % [address, port]
	var previous: int = scanner._seen.get(key, -1)
	for i in range(10):
		OS.delay_msec(5)
		scanner.poll(maxi(now, Time.get_ticks_msec()) + i + 1)
	sender.close()
	return sent and scanner._seen.get(key, -1) > previous


func _discovery(broadcast: String) -> void:
	context = "discovery"
	var scanner := Discovery.new()
	var listener := TCP.new()
	_check(listener.listen(address) == OK, "could not bind TCP for discovery")
	host = Host.new(listener, now)
	var beacons: Array = []
	scanner.found.connect(func(name: String, source: String, port: int) -> void:
		beacons.append([name, source, port]))
	udp_bound = scanner.scan(broadcast, address, 24, false) == OK
	if udp_bound:
		broadcast_delivered = _udp_beacon(scanner, broadcast, listener.port)
		if scanner.scan(broadcast, address, 24, false) == OK:
			limited_delivered = _udp_beacon(scanner, Discovery.LIMITED_BROADCAST, listener.port)
		print("UDP %s → %s: %s. UDP limited broadcast: %s." % [address, broadcast,
			"received" if broadcast_delivered else "no delivery",
			"received" if limited_delivered else "no delivery"])
	else:
		print("UDP port 29290 unavailable. Continuing with TCP discovery.")
	_check(scanner.scan(broadcast, address) == OK, "cannot start TCP discovery")
	beacons.clear()
	_check(host.advertise(broadcast) == OK, "cannot configure directed broadcast")
	_check(host._discovery._listener != null, "could not bind TCP discovery port")
	host._discovery._broadcast = ""
	var queries: Array[Dictionary] = []
	host._discovery._listener.received.connect(func(_peer: int, data: Dictionary) -> void:
		queries.append(data))
	var owner := Guest.new()
	var guest := Guest.new()
	clients.assign([owner, guest])
	owner.join(host.owner_link(), "Owner", 0, now)
	_check(guest.connect_code(Net.join_code(address, listener.port), "Guest", 1) == OK,
		"could not join by the advertised address and port")
	# The code entry point uses real time. Keep that domain for this probe.
	now = Time.get_ticks_msec()
	var max_probes := 0
	for _i in range(140):
		now += 40
		host.poll(now)
		for client: Guest in clients:
			client.poll(now)
		scanner.poll(now)
		max_probes = maxi(max_probes, scanner._probes.size())
		OS.delay_msec(1)
		if not beacons.is_empty() and guest.joined:
			break
	var details: Dictionary = scanner.lobbies.get("%s:%d" % [address, listener.port], {})
	_check(guest.joined and beacons == [["Twenty-Nine", address, listener.port]]
		and queries == [{"type": "who"}] and max_probes <= 32 and details.get("people") == 2
		and details.get("open_seats") == 2, "TCP discovery/join failed on " + address)
	if not failed:
		print("TCP %s:%d: found lobby with two people and two open seats." % [address, Discovery.DISCOVERY_PORT])
	if scanner._scanner.is_bound():
		_check(_udp_beacon(scanner, address, listener.port), "UDP unicast did not reach discovery")
	else:
		scanner._record(address, {"type": "lobby", "name": "Twenty-Nine", "port": listener.port,
			"people": -1, "open_seats": -1}, true)
	_check(beacons.size() == 1 and scanner.lobbies.size() == 1, "UDP and TCP discovery did not deduplicate")
	owner.start()
	_ticks(10)
	beacons.clear()
	_ticks(30)
	scanner.poll(now)
	_check(host.game.phase != "idle" and beacons.is_empty() and scanner.lobbies.is_empty()
		and host._discovery._listener == null, "started match kept advertising")
	_hit("discovery")
	scanner.close()
	_cleanup()


func _match(count: int) -> void:
	host = Host.new(_listener(), now)
	host._rng.seed = 503214 + count + (10 if tcp else 0)
	for i in range(count):
		var client := AuditedGuest.new()
		client.make_listener = _listener
		var errors: Array[String] = []
		client.error.connect(func(reason: String) -> void: errors.append(reason))
		clients.append(client)
		notices.append(errors)
		var changes: Array[String] = []
		switches[client] = changes
		client.host_changed.connect(func(name: String) -> void: changes.append(name))
	clients[0].join(host.owner_link(), "Player 0", 0, now)
	_ticks(3)
	_check(clients[0].joined, "the owner did not join through the guest interface")
	clients[0].start()
	_ticks(3)
	_check("At least two connected players are required" in notices[0], "started with one human")
	_probes()
	if failed:
		return
	for i in range(1, count):
		clients[i].join(_remote(), "Player %d" % i, i, now)
	_ticks(5)
	for client: Guest in clients:
		_check(client.joined and client.lobby.players.size() == 4, "player did not join the lobby")
	if failed:
		return
	var initial := clients[0].lobby.duplicate(true)
	clients[1].configure("Ignored", 0, 5, Game.default_rules())
	_ticks(3)
	_check(clients[0].lobby == initial and "Only the host can do that" in notices[1],
		"nonowner changed lobby settings")
	var rules := Game.default_rules()
	rules.merge({"forced_dealer": true, "compulsory_ask": true, "joker": true, "reverse": true,
		"double": count != 2, "single_hand": count == 4}, true)
	clients[0].configure("Nearby", count % 2, 5, rules)
	if count < 4:
		clients[1].choose_seat(3)
		_ticks(3)
		_check(clients[1].view.seat == 3, "guest did not move to an empty seat")
		clients[1].choose_seat(1)
		_ticks(3)
	clients[0].swap(0, 1)
	_ticks(4)
	_check(clients[0].view.seat == 1 and clients[1].view.seat == 0
		and clients[0].lobby.host == 1, "swap did not follow player identities")
	clients[0].swap(1, 0)
	_ticks(3)
	if count == 4:
		_probe({"type": "hello", "version": Wire.VERSION, "name": "Fifth", "seat": -1}, "Lobby is full")
	clients[0].start()
	_ticks(4)
	_check(host.game.phase != "idle" and host.game.rules == rules, "configured match did not start")
	var turns := host._revision
	clients[1].transport.send(Local.SERVER, {"type": "act", "revision": turns - 1, "action": {"type": "pass"}})
	clients[1].act({"type": "play", "card": "Js"})
	_ticks(3)
	_check("Turn has changed or expired" in notices[1] and "Action is illegal" in notices[1]
		and host._revision == turns, "stale or illegal action affected the turn")
	for _i in range(65):
		_tick()
		if host._revision > turns and host.game.turn() >= 0:
			break
	_check(host._revision > turns, "a silent player's turn never timed out")
	_hit("timed move")
	_exercise_dropout()
	if count > 2:
		_standby_leaves()
	if count == 2:
		_late_join()
	_resume_without_successor(count == 2)
	_silent_standby()
	if failed:
		return
	_handoff()
	if failed:
		return
	_sudden_loss(count)
	for i in range(10000):
		if failed or host.game.phase == "match_over":
			break
		if i % 23 == 0 and rng.randf() < 0.30:
			_random_dropout()
		if i % 3 == 0:
			_play()
		_tick()
	_ticks(5)
	_check(host.game.phase == "match_over", "whole match did not finish")
	for client: Guest in clients:
		if client.joined:
			_check(client.view.get("winner") == host.game.winner, "client missed match result")
	if not failed:
		print("%s: winner %d after %d updates" % [context, host.game.winner, host._revision])


func _probes() -> void:
	_probe({"type": "hello", "version": Wire.VERSION + 1}, "Protocol version mismatch")
	_probe({"type": "start"}, "Handshake required")
	_probe({"type": "hello", "version": Wire.VERSION, "name": "Extra", "seat": 3, "surprise": true},
		"Malformed request")
	_probe({"type": "hello", "version": Wire.VERSION, "token": "0".repeat(32)}, "Return token is unknown")
	_probe({"type": "hello", "version": Wire.VERSION, "token": clients[0].token,
		"session": host.session, "min_epoch": host.epoch + 1}, "Session or epoch has moved")
	_probe({}, "Handshake timed out")
	_probe({}, "Invalid TCP frame length" if tcp else "Malformed JSON message", true)
	_probe({}, "Message rate exceeded", false, true)


func _probe(message: Dictionary, expected: String, corrupt: bool = false, flood: bool = false) -> void:
	var link := _remote()
	if link == null:
		_check(false, "probe connection could not open")
		return
	var replies: Array = []
	link.received.connect(func(_peer: int, reply: Dictionary) -> void: replies.append(reply))
	var on_connected := func(peer: int) -> void:
		if corrupt and link is TCP:
			var frame := PackedByteArray()
			frame.resize(4)
			frame.encode_u32(0, Wire.MAX_BYTES + 1)
			link._queue(peer, frame)
		elif corrupt:
			link._send_payload(peer, "{broken".to_utf8_buffer())
		elif flood:
			link.send(peer, {"type": "hello", "version": Wire.VERSION, "name": "Probe", "seat": 1})
			for _i in range(40):
				link.send(peer, {"type": "pong"})
		elif not message.is_empty():
			link.send(peer, message)
	link.connected.connect(on_connected)
	for _i in range(32):
		_tick(flood)
		link.poll(now)
		if not replies.is_empty() and replies.back().type == "refused":
			break
	_check(not replies.is_empty() and replies.back().type == "refused"
		and replies.back().reason.begins_with(expected), "missing refusal for " + expected)
	link.connected.disconnect(on_connected)
	link.close()
	_ticks(3)
	if flood:
		# Let the probe's lobby reservation expire before seating the match players.
		_ticks(81)
	_hit("refusals")


func _exercise_dropout() -> void:
	var client := clients.back() as Guest
	var token := client.token
	var seat: int = client.view.seat
	watcher = client
	if clients.size() > 2:
		# Keep TCP open and stop polling a regular guest. Heartbeats must detect this too.
		for _i in range(52):
			_play()
			_tick()
	else:
		watcher = null
		client.leave()
		_ticks(4)
	watcher = null
	_check(host._seats[seat].peer < 0 and host._seats[seat].grace_until > now,
		"silent guest was not placed in grace")
	var grace: int = host._seats[seat].grace_until
	while now + 250 < grace and not failed:
		_play(watcher)
		_tick()
		_check(host._seats[seat].grace_until == grace, "grace period ended early")
	_tick()
	_check(host._seats[seat].grace_until == 0 and host._seats[seat].peer < 0,
		"bot takeover did not begin at 20 seconds")
	_ticks(4)
	client.resume(_remote(), token, now)
	_ticks(5)
	_check(client.joined and client.view.seat == seat, "return after bot takeover lost the seat")
	_hit("heartbeat, grace, return")


func _standby_leaves() -> void:
	_check(host._standby.get("seat", -1) == 1, "wrong initial standby")
	var standby := clients[1]
	if tcp:
		standby.close()
	else:
		standby.leave()
	_ticks(10)
	_check(host.authority and host._standby.get("seat", -1) == 2
		and standby._standby_save.is_empty() and clients[2]._standby_save.has("game"),
		"departure did not move the standby copy to the next seat")
	standby.resume(_remote(), standby.token, now)
	_ticks(12)
	_check(standby.joined and host._standby.get("seat", -1) == 1
		and clients[2]._standby_save.is_empty(), "earlier seat did not reclaim standby")
	_hit("standby departure and reselection")


func _resume_without_successor(report: bool) -> void:
	# Suspend just after a heartbeat so the standby is still listening at the deadline.
	for _i in range(12):
		_tick()
		if clients[1]._seen == now:
			break
	var original := host
	var old_revision := host._revision
	var old_epoch := host.epoch
	var owner := clients[host.host_seat]
	if report:
		host.application_resumed()
	else:
		# No guest has missed a full heartbeat timeout.
		now += Peer.SUSPEND_MS
	_tick()
	var until := host._resume_until
	_check(until == now + Peer.CHECK_MS and host._revision == old_revision,
		"resumed host acted before checking for a successor")
	while now < until and not failed:
		_tick()
	_check(host == original and host.authority and host.epoch == old_epoch and owner.joined
		and host._resume_until == 0, "host did not continue after a three-second check")
	for _i in range(24):
		_play()
		_tick()
		if host._revision > old_revision:
			break
	_check(host._revision > old_revision, "turns stalled after resume without a successor")
	_hit("resume without successor")


func _silent_standby() -> void:
	var seat: int = host._standby.get("seat", -1)
	_check(seat == 1, "missing standby before silent departure")
	if failed:
		return
	for _i in range(160):
		if host.game.turn() == seat:
			break
		_play()
		_tick()
	_check(host.game.turn() == seat, "could not start silent departure on standby's turn")
	var standby := clients[seat]
	var original := host
	var before := host.epoch
	var replica_epoch: int = standby._standby_save.get("epoch", -1)
	var revision := host._revision
	var deadline := now + Host.GRACE_MS + int(host._settings.seconds) * 1000
	var previous_move := now
	var taken_over := false
	watcher = standby
	while now < deadline and not taken_over and not failed:
		var before_tick := host._revision
		var standby_turn := host.game.turn() == seat
		_tick()
		_check(host == original and host.authority, "running host retired after standby went silent")
		if host._revision != revision:
			_check(now - previous_move <= Host.GRACE_MS + int(host._settings.seconds) * 1000,
				"running host waited longer than grace plus the turn")
			revision = host._revision
			previous_move = now
		taken_over = host._seats[seat].peer < 0 and host._seats[seat].grace_until == 0
		if taken_over and standby_turn:
			_check(host._revision > before_tick, "bot did not play when the standby's grace ended")
		if host._seats[seat].peer < 0:
			var expected := 2 if clients.size() > 2 else -1
			_check(host._standby.get("seat", -1) == expected and host.epoch > replica_epoch + 1,
				"host did not immediately replace the standby and supersede its saved epoch")
	_check(taken_over,
		"silent standby did not become a playing bot within grace plus the turn")
	watcher = null
	standby.resume(_remote(), standby.token, now)
	_ticks(12)
	_check(standby.joined and standby.epoch == host.epoch and host.epoch > before,
		"silent standby could not return to the continuing host")
	_hit("silent standby and bounded progress")


func _late_join() -> void:
	var late := Guest.new()
	clients.append(late)
	late.join(_remote(), "Late player", 3, now)
	_ticks(4)
	_check(late.joined and late.view.seat == 3 and late.view.hand == host.game.view(3).hand,
		"late join did not receive its seat view")
	late.leave()
	_ticks(4)
	_check(not late.joined, "leave did not release the connection")
	clients.pop_back()
	_hit("late join and leave")


func _handoff() -> void:
	# Continue through several moves before saving the exact authority state.
	for _i in range(12):
		_play()
		_tick()
	var roundtrip: Dictionary = JSON.parse_string(JSON.stringify(host.to_dict()))
	var restored: Host = Host.from_dict(roundtrip, Local.new(), now)
	_check(restored != null and restored.game.to_dict() == host.game.to_dict(),
		"session JSON restore changed engine state")
	if restored != null:
		_check(restored.to_dict() == host.to_dict(), "session JSON restore lost timers or players")
		restored.close()
	successor = clients[1]
	next_listener = _listener()
	redirects.clear()
	for i in range(clients.size()):
		if clients[i] != successor:
			clients[i].redirected.connect(_redirect.bind(i), CONNECT_ONE_SHOT)
	successor.handoff_offered.connect(_accept)
	successor.promoted.connect(_promoted)
	clients[0].handoff()
	for _i in range(24):
		_tick()
		if retired != null and clients.all(func(client: Guest) -> bool: return client.joined):
			break
	_check(retired != null and not retired.authority and host.host_seat == 1
		and redirects.size() == clients.size() - 1
		and clients.all(func(client: Guest) -> bool: return client.joined),
		"coordinated host change did not reconnect the players")
	_ticks(4)
	_check(retired != null and retired.transport.drained(), "retired listener did not drain")


func _accept() -> void:
	_check(successor.accept_handoff(next_listener), "successor could not accept")


func _promoted(new_host: Host) -> void:
	_check(new_host.game.to_dict() == before_handoff.game, "handoff changed the exact engine save")
	retired = host
	host = new_host


func _redirect(destination: String, port: int, index: int) -> void:
	redirects[clients[index]] = true
	_check(destination == (address if tcp else "") and port == (next_listener.port if tcp else 0),
		"player %d redirected to %s:%d, expected %s:%d" % [
			index, destination, port, address if tcp else "", next_listener.port if tcp else 0,
		])
	# The successor and redirects can arrive in either socket polling order.


func _sudden_loss(count: int) -> void:
	before_handoff = {}
	var original := host
	var old_seat := host.host_seat
	var chosen := -1
	# Play to a deterministic random point in each match, after the new standby has a copy.
	for _i in range(rng.randi_range(10, 48)):
		_play()
		_tick()
	chosen = host._standby.get("seat", -1)
	_check(chosen >= 0 and chosen != old_seat, "no standby before sudden loss")
	if failed:
		return
	var old_token := clients[old_seat].token
	var old_endpoint := clients[old_seat].recovery_endpoint()
	var previous := clients[chosen]._standby_save.duplicate(true)
	var new_owner := clients[chosen]
	var on_promoted := func(new_host: Host) -> void:
		_check(new_host.epoch == original.epoch + 1 and new_host.session == original.session
			and new_host.host_seat == chosen and new_host.game.to_dict() == previous.game
			and new_host._revision == previous.revision, "sudden promotion restored the wrong epoch or state")
		host = new_host
		sudden_promotions += 1
	new_owner.promoted.connect(on_promoted)
	old_host = original
	old_guest = clients[old_seat]
	host_suspended = true
	var promote_at: int = new_owner._seen + Wire.SILENCE_MS
	if count == 3:
		# Simulate a closed socket instead of a suspended host with silent sockets.
		original.close()
	while now + 250 < promote_at and not failed:
		_tick()
		_check(host == original, "standby opened before ten seconds of silence")
	for _i in range(24):
		_tick()
		if host != original and _others_joined():
			break
	new_owner.promoted.disconnect(on_promoted)
	_check(host != original and _others_joined(), "players did not follow the promoted standby")
	if failed:
		return
	var grace: int = host._seats[old_seat].grace_until
	_check(grace > now and host._seats[old_seat].peer < 0
		and switches[new_owner].back() == "Player %d" % chosen, "missing old host grace or host_changed")
	if count == 2:
		while now + 250 < grace and not failed:
			_play()
			_tick()
			_check(host._seats[old_seat].grace_until == grace, "old host's grace ended early")
		_tick()
		_check(host._seats[old_seat].grace_until == 0 and host._seats[old_seat].peer < 0,
			"old host did not become a bot")
		var before := host._revision
		for _i in range(30):
			_play()
			_tick()
		_check(host._revision > before, "the only guest and bots could not continue")
	var old_revision := original._revision
	if tcp and count == 3:
		var restarted := AuditedGuest.new()
		restarted.make_listener = _listener
		var changes: Array[String] = []
		switches[restarted] = changes
		restarted.host_changed.connect(func(name: String) -> void: changes.append(name))
		old_guest.close()
		clients[old_seat] = restarted
		old_guest = restarted
		_check(restarted.recover(old_token, old_endpoint, now) == OK, "cold restart rejected recovery endpoint")
		_hit("cold restart")
	host_suspended = false
	for _i in range(48):
		_play()
		_tick()
		if old_guest.joined and old_guest.epoch == host.epoch:
			break
	_check(not original.authority and original._revision == old_revision and old_guest.joined
		and old_guest.epoch == host.epoch and old_guest.view.get("seat") == old_seat
		and old_guest.token == old_token and switches[old_guest].back() == "Player %d" % chosen,
		"the lower epoch advanced or the old host failed to rejoin as a guest")
	_hit("sudden loss, higher epoch and return")
	old_guest = null
	var signals := [0, 0]
	var on_events := func(list: Array) -> void: signals[0] += list.size()
	var on_turn := func(legal: Array) -> void: signals[1] += int(not legal.is_empty())
	new_owner.events.connect(on_events)
	new_owner.your_turn.connect(on_turn)
	for _i in range(120):
		_play()
		_tick()
		if signals[0] > 0 and signals[1] > 0:
			break
	new_owner.events.disconnect(on_events)
	new_owner.your_turn.disconnect(on_turn)
	_check(signals[0] > 0 and signals[1] > 0, "events or turn controls stopped after recovery")


func _others_joined() -> bool:
	for client: Guest in clients:
		if client != old_guest and (not client.joined or client.epoch != host.epoch):
			return false
	return true


func _split_listener(partition: Dictionary) -> Local:
	var listener := _listener()
	listener.set("partition", partition)
	listener.set("audit", func(_peer: int, _message: Dictionary) -> void: pass)
	return listener


func _network_split() -> void:
	var partition := {"cut": false}
	host = Host.new(_split_listener(partition), now)
	host._rng.seed = 503214
	var owner := Guest.new()
	var standby := AuditedGuest.new()
	standby.make_listener = _split_listener.bind(partition)
	clients.assign([owner, standby])
	owner.join(host.owner_link(), "Owner", 0, now)
	_ticks(4)
	standby.join(_remote(), "Standby", 1, now)
	_ticks(4)
	owner.configure("Split", 1, 5, Game.default_rules())
	owner.start()
	_ticks(8)
	_check(not standby._standby_save.is_empty(), "split standby did not receive a save")
	if failed:
		return
	var saved := host.to_dict()
	var tokens := [owner.token, standby.token]
	standby.promoted.connect(func(promoted_host: Host) -> void: split_host = promoted_host, CONNECT_ONE_SHOT)
	partition.cut = true
	host.transport.drop(host._standby.peer)
	for _i in range(60):
		_tick()
		if split_host != null and standby.joined:
			break
	_check(split_host != null and standby.joined and host.authority
		and host.epoch > split_host.epoch, "partition did not create two active epochs")
	if failed:
		return
	var original_revision := host._revision
	var split_revision := split_host._revision
	for _i in range(130):
		_tick()
		if host._revision > original_revision and split_host._revision > split_revision:
			break
	_check(host._revision > original_revision and split_host._revision > split_revision,
		"one side of the partition stopped advancing")
	partition.cut = false
	_wait_for_merge(host, split_host, standby, 1)
	_hit("network split healed")
	_cleanup()
	if not failed:
		_equal_epoch_split(saved, tokens, false)
		_cleanup()
	if not failed:
		_equal_epoch_split(saved, tokens, true)


func _equal_epoch_split(saved: Dictionary, tokens: Array, extra_action: bool) -> void:
	var left := _split_listener({})
	var right := _split_listener({})
	right.recovery_bus = left.recovery_bus
	var snapshot := saved.duplicate(true)
	snapshot.peers = [Peer.address(left, 0), Peer.address(right, 1)]
	snapshot.host_seat = 0
	host = Host.from_dict(snapshot, left, now)
	snapshot.host_seat = 1
	if extra_action:
		snapshot.actions += 1
	split_host = Host.from_dict(snapshot, right, now)
	var owner := Guest.new()
	var other := Guest.new()
	clients.assign([owner, other])
	owner.resume(host.owner_link(), tokens[0], now)
	other.resume(split_host.owner_link(), tokens[1], now)
	if extra_action:
		_wait_for_merge(split_host, host, owner, 0)
		_hit("equal epoch resolved by accepted actions")
	else:
		_wait_for_merge(host, split_host, other, 1)
		_hit("equal epoch and actions resolved by seat")


func _wait_for_merge(winner: Host, loser: Host, guest: Guest, seat: int) -> void:
	var loser_revision := -1
	for _i in range(28):
		_tick()
		if not loser.authority:
			if loser_revision < 0:
				loser_revision = loser._revision
			_check(loser._revision == loser_revision, "losing authority kept accepting moves")
			if guest.joined and guest.lobby.host == winner.host_seat:
				break
	_check(winner.authority and not loser.authority and guest.joined and guest.epoch == winner.epoch
		and guest.lobby.get("host") == winner.host_seat and guest.view.get("seat") == seat
		and winner._seats[seat].peer >= 0, "losing host did not rejoin the winning session")


func _random_dropout() -> void:
	var client := clients[rng.randi_range(0, clients.size() - 1)]
	if not client.joined or client.view.get("seat") in [host.host_seat, host._standby.get("seat")]:
		return
	var token := client.token
	var seat: int = client.view.seat
	client.close()
	_ticks(rng.randi_range(1, 4))
	client.resume(_remote(), token, now)
	_ticks(5)
	_check(client.joined and client.view.seat == seat, "random reconnect changed seats")
	_hit("random reconnect")


func _play(excluded: Guest = null) -> void:
	for client: Guest in clients:
		if client != excluded and client != watcher and not client.legal.is_empty() \
				and client.revision == host._revision and host.game.turn() == client.view.seat:
			var move: Dictionary = client.legal[0]
			for action: Dictionary in client.legal:
				if action.get("mode") == "seventh":
					move = action
					break
			if move.get("mode") != "seventh":
				move = AI.choose(client.view, client.legal, 1, rng)
			client.act(move)
			break


func _tick(fast: bool = false) -> void:
	now += 1 if fast else 250
	if retired != null:
		retired.poll(now)
	if old_host != null and not host_suspended:
		old_host.poll(now)
	if host != null and (not host_suspended or host != old_host):
		host.poll(now)
	if split_host != null:
		split_host.poll(now)
	for client: Guest in clients:
		if client != watcher and (not host_suspended or client != old_guest):
			client.poll(now)
	if retired != null:
		for client: Guest in redirects:
			if client.transport == null and client._recover_at == 0 and not host_suspended:
				client.resume(_remote(), client.token, now)
	if tcp or context == "discovery":
		OS.delay_msec(1)


func _ticks(count: int) -> void:
	for _i in range(count):
		if failed:
			break
		_tick()


func _audit(peer: int, message: Dictionary) -> void:
	if message.type == "standby":
		var seat: int = message.get("seat", -1)
		_check(Wire.fields(message, ["type", "seat", "save"]) and seat >= 0 and seat != host.host_seat
			and peer == host._seats[seat].peer and peer in [host._standby.get("peer"), host._offer.get("peer")]
			and message.save == host.to_dict(), "standby copy addressed to the wrong seat")
		return
	if message.type == "promote":
		_check(not host.authority and peer == host._seats[1].peer, "planned successor was not fenced")
		before_handoff = host.to_dict()
		promotions += 1
	audited += 1
	var allowed: Array = []
	if message.type == "state":
		var seat: int = host._connections[peer].seat
		_check(message.view.seat == seat and message.view.hand == host.game.hands[seat]
			and message.legal == host.game.legal(seat), "view or legal actions addressed to the wrong seat")
		allowed.assign(host.game.hands[seat])
		for trick: Dictionary in host.game.history:
			for play: Dictionary in trick.cards:
				allowed.append(play.card)
		for play: Dictionary in host.game.trick:
			allowed.append(play.card)
		if host.game.revealed or seat == host.game.bidder:
			allowed.append(host.game.indicator)
		elif host.game.solo < 0:
			_check(message.view.trump == {"revealed": false}, "private trump metadata leaked")
			hidden_sevenths += int(host.game.mode == "seventh" and host.game.indicator != "")
		for event: Dictionary in message.events:
			if event.type == "deal":
				_check(event.count == 4 and event.has("cards") == (event.seat == seat),
					"deal packet disclosed the wrong fields")
	_check(_only_visible(message, allowed), "player message contained a hidden card or authority state")


func _only_visible(value: Variant, allowed: Array) -> bool:
	if value is Dictionary:
		for key: String in value:
			if key in ["save", "stock", "hands", "rng_seed", "rng_state", "bot_seed", "bot_state", "token_hash"] \
					or (key == "card" and value[key] == "joker" and "joker" not in allowed) \
					or not _only_visible(key, allowed) or not _only_visible(value[key], allowed):
				return false
	elif value is Array:
		for item: Variant in value:
			if not _only_visible(item, allowed):
				return false
	elif value is String and (value in deck or value in ["2s", "2h", "2d", "2c"]):
		return value in allowed
	return true


func _cleanup() -> void:
	for client: Guest in clients:
		client.close()
	clients.clear()
	notices.clear()
	redirects.clear()
	switches.clear()
	if host != null:
		host.close()
		host = null
	if retired != null:
		retired.close()
		retired = null
	if old_host != null:
		old_host.close()
		old_host = null
	if split_host != null:
		split_host.close()
		split_host = null
	old_guest = null
	host_suspended = false
	successor = null
	next_listener = null
	watcher = null


func _relay_run() -> void:
	context = "relay refuses unknown rooms"
	_check(not Net.relay_address().is_empty(), "use --relay ws://127.0.0.1:PORT")
	if failed:
		quit(1)
		return
	var wrong := Relay.new()
	var refused := Guest.new()
	var reasons: Array[String] = []
	refused.error.connect(func(reason: String) -> void: reasons.append(reason))
	_check(wrong.connect_code("AAAA-AAAA-AAAA-AAAA") == OK, "valid code format could not be opened")
	refused.join(wrong, "Wrong code")
	clients.append(refused)
	_relay_wait(func() -> bool: return not reasons.is_empty(), 11000, "wrong code received no refusal")
	_check(not refused.joined and not wrong.online(), "wrong code opened a room")
	_cleanup()
	for count in range(2, 5):
		if failed:
			break
		context = "relay/%d players" % count
		_relay_match(count)
		_cleanup()
	quit(1 if failed else 0)


func _relay_match(count: int) -> void:
	Relay.frames_sent = 0
	Relay.upgrade_attempts = 0
	Relay.keepalives_sent = 0
	var started_at := Time.get_ticks_msec()
	var link := Relay.new()
	_check(link.listen() == OK, "table could not be created")
	now = Time.get_ticks_msec()
	host = Host.new(link, now)
	host._rng.seed = 503214 + count
	for i in range(count):
		var player := Guest.new()
		player.promoted.connect(_relay_promoted)
		clients.append(player)
	var owner := clients[0]
	owner.join(host.owner_link(), "Player 0", 0, now)
	_relay_wait(func() -> bool: return link.online() and owner.joined, 8000, "table did not open")
	for i in range(1, count):
		_check(clients[i].connect_relay(link.invitation, "Player %d" % i, i) == OK, "could not use invitation")
	_relay_wait(func() -> bool: return clients.all(func(player: Guest) -> bool: return player.joined),
		9000, "players did not authenticate and join")
	if failed:
		return
	var rules := Game.default_rules()
	rules.merge({"forced_dealer": true, "compulsory_ask": true, "under_half": true}, true)
	owner.configure("Internet", 2, 45, rules)
	owner.start()
	_relay_wait(func() -> bool: return not host._standby.is_empty() and not clients[1]._standby_proof.is_empty(),
		4000, "standby did not receive a signed grant and a save")
	if failed:
		return
	var returner := clients.back() as Guest
	var token := returner.token
	var seat: int = returner.view.seat
	var returning_link := returner.transport as Relay
	var initial_id := returning_link._socket_id
	returning_link._offline("Simulated network change")
	_relay_wait(func() -> bool: return returner.joined and returning_link.online() \
		and returning_link._socket_id != initial_id, 8000, "the guest socket did not reconnect")
	_check(returner.token == token and returner.view.get("seat", -1) == seat,
		"reconnected guest lost the original seat or token")
	# The proof from before the reconnect may still be there for a moment: wait for the one the host grants afterwards.
	var settled := [now]
	_relay_wait(func() -> bool:
		# Whoever the host chose as standby must hold the grant, not always the same person.
		if not clients.any(func(c: Guest) -> bool: return c.view.get("seat") == host._standby.get("seat", -1) \
				and not c._standby_proof.is_empty()):
			settled[0] = now
		return now - settled[0] >= 1000, 5000, "standby save not restored after reconnect")
	if failed:
		return
	if count == 4:
		_relay_packets(link)
		_relay_full(link.room)
		_relay_cold_return(link.invitation)
	if count == 3:
		var old_epoch := host.epoch
		var owner_token := owner.token
		owner.handoff()
		_relay_wait(func() -> bool: return host.host_seat == 1 and owner.joined and owner.view.get("seat") == 0 \
			and owner.lobby.get("host") == 1, 9000, "planned host change did not complete")
		_check(host.epoch > old_epoch and owner.token == owner_token, "planned handoff lost epoch or token")
	if count == 2:
		var old_epoch := host.epoch
		var owner_token := owner.token
		var started := Time.get_ticks_msec()
		old_host = host
		old_guest = owner
		host_suspended = true
		# A sleeping device sends no application pings. Leave its socket open for relay expiry.
		_relay_wait(func() -> bool: return host != old_host and host.host_seat == 1, 22000,
			"silent host did not yield to the standby within 22 seconds")
		_check(Time.get_ticks_msec() - started <= 30000 and host.epoch > old_epoch,
			"takeover exceeded the detection budget or failed to raise the epoch")
		host_suspended = false
		_relay_wait(func() -> bool: return old_host == null or (not old_host.authority
			and owner.joined and owner.lobby.get("host") == 1), 9000,
			"returning authority did not rejoin the successor")
		_check(owner.token == owner_token and owner.view.get("seat") == 0,
			"old host lost its seat or token")
	var until := Time.get_ticks_msec() + 240000
	var action_at := 0
	while not failed and host.game.phase != "match_over" and Time.get_ticks_msec() < until:
		if Time.get_ticks_msec() >= action_at:
			_relay_play()
			action_at = Time.get_ticks_msec() + 180
		_relay_tick()
	_check(host.game.phase == "match_over", "whole encrypted match did not finish")
	_relay_wait(func() -> bool: return _relay_has_result(), 4000, "a player missed the encrypted match result")
	if not failed:
		print("%s: winner %d, %d updates, %d incoming binary frames, %d upgrade attempts, %d auto-pings, %.1f s" % [
			context, host.game.winner, host._revision, Relay.frames_sent, Relay.upgrade_attempts,
			Relay.keepalives_sent, (Time.get_ticks_msec() - started_at) / 1000.0])


func _relay_has_result() -> bool:
	return clients.all(func(player: Guest) -> bool:
		return player.joined and player.view.get("winner", -3) == host.game.winner)


func _relay_play() -> void:
	for player in clients:
		if not player.joined or player.legal.is_empty() or player.revision != host._revision \
				or player.view.get("seat") != host.game.turn():
			continue
		var action := AI.choose(player.view, player.legal, 1, rng)
		for move: Dictionary in player.legal:
			if move.type in ["double", "redouble"]:
				action = move
				break
		player.act(action)
		break


func _relay_promoted(successor_host: Host) -> void:
	if not host_suspended:
		retired = host
	host = successor_host


func _relay_tick() -> void:
	now = Time.get_ticks_msec()
	if retired != null:
		retired.poll(now)
	if old_host != null and not host_suspended:
		old_host.poll(now)
	if host != null and (not host_suspended or host != old_host):
		host.poll(now)
	for client: Guest in clients:
		if not host_suspended or client != old_guest:
			client.poll(now)
	OS.delay_msec(5)


func _relay_wait(condition: Callable, timeout: int, failure: String) -> void:
	var deadline := Time.get_ticks_msec() + timeout
	while not failed and not condition.call() and Time.get_ticks_msec() < deadline:
		_relay_tick()
	_check(condition.call(), failure)


func _relay_packets(server: Relay) -> void:
	var sender := clients[1].transport as Relay
	var foreign := clients[2].transport as Relay
	var channel: Dictionary = sender._peers[sender._server_id]
	var next: int = channel.sent + 1
	var payload := Wire.encode({"type": "pong"})
	var valid := sender._security.seal(channel.key, "pair", sender.room, sender._socket_id,
		sender._server_id, next, payload)
	var tampered := valid.duplicate()
	tampered[-1] ^= 1
	var ahead := sender._security.seal(channel.key, "pair", sender.room, sender._socket_id,
		sender._server_id, next + 1, payload)
	var rejected := server.rejected_frames
	sender._put(sender._server_id, tampered)
	sender._put(sender._server_id, ahead)
	foreign._put(foreign._server_id, valid)
	_check(sender._put(sender._server_id, valid), "valid frame could not follow damaged frames")
	channel.sent = next
	sender._put(sender._server_id, valid)
	_relay_wait(func() -> bool: return server.rejected_frames >= rejected + 4, 2000,
		"tampered, skipped-counter, foreign and replayed packets were not all rejected")
	_check(server._peers[sender._socket_id].read == next and clients[1].joined,
		"a rejected packet advanced the authenticated counter or closed the seat")


func _relay_full(room: String) -> void:
	var extras: Array[WebSocketPeer] = []
	for i in range(3):
		var socket := WebSocketPeer.new()
		socket.supported_protocols = PackedStringArray([Relay.SUBPROTOCOL])
		socket.handshake_headers = PackedStringArray(["Authorization: Bearer " + Net.relay_key()])
		_check(socket.connect_to_url(Net.relay_address() + "/v1/join/" + room) == OK,
			"extra socket could not start")
		extras.append(socket)
		Relay.upgrade_attempts += 1
		var ready := func() -> bool:
			socket.poll()
			return socket.get_ready_state() != WebSocketPeer.STATE_CONNECTING
		_relay_wait(ready, 4000, "room capacity response timed out")
		_check(socket.get_ready_state() == (WebSocketPeer.STATE_OPEN if i < 2 else WebSocketPeer.STATE_CLOSED),
			"room did not enforce six sockets")
	for socket: WebSocketPeer in extras:
		socket.close()
		socket.poll()


func _relay_cold_return(invitation: String) -> void:
	if failed:
		return
	var previous := clients[3]
	var token := previous.token
	var endpoint := previous.recovery_endpoint()
	previous.transport._offline("Simulated app shutdown")
	previous.close()
	_relay_wait(func() -> bool: return host._seats[3].get("grace_until", 0) > now,
		4000, "disconnected seat did not enter grace")
	if failed:
		return
	var grace: int = host._seats[3].grace_until
	_relay_wait(func() -> bool: return host._seats[3].get("grace_until", -1) == 0,
		21000, "bot did not take over after grace")
	_check(now >= grace and host._seats[3].peer == -1, "grace ended early or seat was dropped")
	var returning := Guest.new()
	clients[3] = returning
	_check(returning.recover(token, endpoint, now, invitation) == OK, "saved relay endpoint could not be used")
	_relay_wait(func() -> bool: return returning.joined and returning.view.get("seat", -1) == 3,
		5000, "cold resume after bot takeover did not reclaim the seat")
