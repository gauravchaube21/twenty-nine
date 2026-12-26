extends RefCounted

const Game = preload("res://core/game.gd")
const AI = preload("res://core/ai.gd")
const Wire = preload("res://net/protocol.gd")
const Redact = preload("res://net/redact.gd")
const Local = preload("res://net/transport_local.gd")
const TCP = preload("res://net/transport_tcp.gd")
const Relay = preload("res://net/transport_relay.gd")
const Peer = preload("res://net/session_peer.gd")
const Discovery = preload("res://net/transport_discovery.gd")

const GRACE_MS := 20000
const BETWEEN_MS := 750
const PROBE_RETRY_MS := 750
const SAVE_VERSION := 1

var transport: Local
var game := Game.new()
var authority := true
var host_seat := -1
var session := ""
var epoch := 1
var _settings := {"name": "Twenty-Nine", "bot": 1, "seconds": 45, "rules": Game.default_rules()}
var _seats := [{}, {}, {}, {}]
var _connections: Dictionary = {}
var _owner_peer := -1
var _rng := RandomNumberGenerator.new()
var _crypto := Crypto.new()
var _discovery: Discovery
var _revision := 0
var _actions := 0
var _now := 0
var _turn_at := 0
var _paused_turn_ms := -1
var _next_hand_at := 0
var _ping_at := 0
var _offer: Dictionary = {}
var _offer_number := 0
var _publishing := false
var _lobby_dirty := false
var _standby: Dictionary = {}
var _known_peers: Dictionary = {}
var _probes: Dictionary = {}
var _hints: Dictionary = {}
var _probe_at := 0
var _resume_until := 0
var _resumed := false
var _wall_ms := 0
var _winner: Dictionary = {}


func _init(link: Local, now: int = -1) -> void:
	transport = link
	_now = Time.get_ticks_msec() if now < 0 else now
	_ping_at = _now + Wire.PING_MS
	_wall_ms = int(Time.get_unix_time_from_system() * 1000.0) if now < 0 else 0
	session = _crypto.generate_random_bytes(16).hex_encode()
	_rng.randomize()
	transport.connected.connect(_connected)
	transport.received.connect(_received)
	transport.disconnected.connect(_disconnected)
	transport.fault.connect(_refuse)
	if transport is Relay:
		transport.authority_seen.connect(_consider)
		transport.socket_restored.connect(_relay_restored)
		transport.room_closed.connect(_relay_closed)


func owner_link() -> Local:
	if _owner_peer >= 0:
		return null
	var link: Local = transport.attach_local()
	if link != null:
		link.owner_link = true
		_owner_peer = link.local_peer
	return link


func advertise(broadcast: String) -> Error:
	if not transport is TCP or transport.port == 0 or game.phase != "idle":
		return ERR_UNCONFIGURED
	if _discovery != null:
		_discovery.close()
	_discovery = Discovery.new()
	return _discovery.announce(transport.address, broadcast)


func close() -> void:
	authority = false
	_clear_probes()
	if _discovery != null:
		_discovery.close()
	transport.close()


func application_resumed() -> void:
	_resumed = true


func poll(now: int = -1) -> void:
	var previous := _now
	# The monotonic clock can stop during device sleep.
	var wall := int(Time.get_unix_time_from_system() * 1000.0) if now < 0 else 0
	_now = Time.get_ticks_msec() if now < 0 else now
	if transport is Relay:
		if authority and _live_match() and (_resumed or _now - previous > Peer.SUSPEND_MS \
				or (_wall_ms > 0 and wall - _wall_ms > Peer.SUSPEND_MS)):
			_resume_until = _now + Peer.CHECK_MS
		transport.poll(_now)
	elif authority and game.phase != "idle":
		if _resumed or _now - previous > Peer.SUSPEND_MS \
				or (_wall_ms > 0 and wall - _wall_ms > Peer.SUSPEND_MS):
			_clear_probes()
			_probe_at = _now
			if not _known_peers.is_empty():
				_resume_until = _now + Peer.CHECK_MS
		_poll_probes()
	_resumed = false
	_wall_ms = wall
	if not _winner.is_empty():
		_yield_authority()
	if _resume_until > _now:
		return
	_resume_until = 0
	if not transport is Relay:
		transport.poll(_now)
	if not _winner.is_empty():
		_yield_authority()
	if not authority:
		return
	var ping := _now >= _ping_at
	for peer: int in _connections.keys():
		if not _connections.has(peer):
			continue
		var entry: Dictionary = _connections[peer]
		if entry.seat < 0 and _now >= entry.since + Wire.HANDSHAKE_MS:
			_refuse(peer, "Handshake timed out")
		elif entry.seat >= 0 and (not transport is Relay or peer == _owner_peer):
			if _now >= entry.seen + Wire.SILENCE_MS:
				_refuse(peer, "Connection timed out", entry.seen)
			elif ping:
				transport.send(peer, {"type": "ping"})
	if ping:
		_ping_at = _now + Wire.PING_MS
	if not _offer.is_empty() and _now >= _offer.until:
		_cancel_offer("Host handoff timed out")
	_expire_grace()
	if game.phase == "idle":
		if _discovery != null and transport is TCP:
			var people := 0
			for player: Dictionary in _seats:
				people += int(player.get("peer", -1) >= 0)
			_discovery.poll(_now, _settings.name, transport.port, people, _seats.count({}))
	elif game.phase == "between" and _now >= _next_hand_at:
		_advance(game.next_hand())
	elif game.turn() >= 0:
		var seat := game.turn()
		var player: Dictionary = _seats[seat]
		if player.is_empty() or (player.peer < 0 and player.grace_until <= _now) \
				or (player.peer >= 0 and _now >= _turn_at):
			var legal := game.legal(seat)
			var action := AI.choose(game.view(seat), legal, _settings.bot, _rng)
			_advance(game.act(seat, action), true)


func to_dict() -> Dictionary:
	var players: Array[Dictionary] = []
	for player: Dictionary in _seats:
		if player.is_empty():
			players.append({})
		else:
			var grace := GRACE_MS if player.peer >= 0 else maxi(0, player.grace_until - _now)
			players.append({"name": player.name, "token_hash": player.token_hash, "grace_ms": grace})
	return {
		"version": SAVE_VERSION, "host_seat": host_seat, "session": session, "epoch": epoch,
		"settings": _settings.duplicate(true),
		"players": players, "game": game.to_dict(), "revision": _revision, "actions": _actions,
		"peers": _known_peers.values(),
		"bot_seed": str(_rng.seed), "bot_state": str(_rng.state),
		"turn_ms": _turn_remaining(), "between_ms": maxi(0, _next_hand_at - _now),
	}


# For an authoritative save or a completed handoff. Never accept this from a player.
static func from_dict(save: Dictionary, link: Local, now: int = -1) -> RefCounted:
	if not Wire.integer(save.get("version"), SAVE_VERSION, SAVE_VERSION) \
			or not Wire.integer(save.get("epoch", 1), 1, Wire.MAX_EPOCH) \
			or (save.has("session") and not Wire.token(save.session)) \
			or not Wire.integer(save.get("host_seat"), -1, 3) \
			or not save.get("settings") is Dictionary or not Wire.settings(save.settings) \
			or not save.get("players") is Array or save.players.size() != 4 \
			or not save.get("game") is Dictionary \
			or not Wire.integer(save.game.get("version"), 1, 1) \
			or not Wire.integer(save.get("revision"), 0, 2147483647) \
			or not Wire.integer(save.get("actions", save.revision), 0, int(save.revision)) \
			or not Wire.integer(save.get("turn_ms"), 0, 180000) \
			or not Wire.integer(save.get("between_ms"), 0, BETWEEN_MS) \
			or not _integer_string(save.get("bot_seed")) or not _integer_string(save.get("bot_state")):
		return null
	var peers: Variant = save.get("peers", [])
	if not peers is Array or peers.size() > 4:
		return null
	for endpoint: Variant in peers:
		if not endpoint is Dictionary or not (Peer.endpoint(endpoint, true, link.room if link is Relay else "")
				or Peer.endpoint(endpoint, false, link.room if link is Relay else "")):
			return null
	var hashes: Array[String] = []
	for player: Variant in save.players:
		if not player is Dictionary:
			return null
		if player.is_empty():
			continue
		var token_hash: Variant = player.get("token_hash")
		if not Wire.valid_name(player.get("name")) or not token_hash is String \
				or token_hash.length() != 64 or not token_hash.is_valid_hex_number(false) \
				or token_hash in hashes or not Wire.integer(player.get("grace_ms"), 0, GRACE_MS):
			return null
		hashes.append(token_hash)
	var host: RefCounted = load("res://net/session_host.gd").new(link, now)
	host.host_seat = int(save.host_seat)
	host.session = save.get("session", host.session)
	host.epoch = int(save.get("epoch", 1))
	host._settings = {"name": save.settings.name, "bot": int(save.settings.bot),
		"seconds": int(save.settings.seconds), "rules": save.settings.rules.duplicate()}
	if host._settings.rules.has("single_points"):
		host._settings.rules["single_points"] = int(host._settings.rules["single_points"])   # JSON made it a float
	host.game = Game.from_dict(save.game)
	host._revision = int(save.revision)
	host._actions = int(save.get("actions", save.revision))
	for endpoint: Dictionary in peers:
		var restored := endpoint.duplicate()
		restored.seat = int(endpoint.seat)
		if restored.has("port"):
			restored.port = int(restored.port)
		host._known_peers[restored.seat] = restored
	host._known_peers.erase(host.host_seat)
	if host.host_seat >= 0:
		Peer.register(link, link.recovery_bus, host.session, host.host_seat)
	host._rng.seed = int(save.bot_seed)
	host._rng.state = int(save.bot_state)
	host._turn_at = host._now + int(save.turn_ms)
	host._next_hand_at = host._now + int(save.between_ms)
	for seat in range(4):
		var player: Dictionary = save.players[seat]
		if not player.is_empty():
			host._seats[seat] = {
				"name": player.name, "token_hash": player.token_hash, "peer": -1,
				"grace_until": host._now + int(player.grace_ms) if player.grace_ms > 0 else 0,
			}
	var actor: int = host.game.turn()
	if actor >= 0 and host._seats[actor].get("grace_until", 0) > host._now:
		host._paused_turn_ms = int(save.turn_ms)
	return host


static func _integer_string(value: Variant) -> bool:
	return value is String and value.length() <= 20 and value.is_valid_int()


func _connected(peer: int) -> void:
	if not authority:
		transport.drop(peer)
		return
	_connections[peer] = {"seat": -1, "since": _now, "seen": _now}


func _received(peer: int, data: Dictionary) -> void:
	if not authority or not _winner.is_empty() or not _connections.has(peer):
		return
	var seat: int = _connections[peer].seat
	if seat < 0 and _now >= _connections[peer].since + Wire.HANDSHAKE_MS:
		_refuse(peer, "Handshake timed out")
		return
	if seat < 0 and data.get("type") == "hello" \
			and Wire.integer(data.get("version"), 0, 65535) and data.version != Wire.VERSION:
		_refuse(peer, "Protocol version mismatch (host version %d)" % Wire.VERSION)
		return
	if not Wire.request(data):
		_refuse(peer, "Malformed request")
		return
	if _resume_until > _now and data.type not in ["hello", "pong", "standby_ready", "session_query"]:
		_error(peer, "Host is checking for a successor")
		return
	if seat < 0:
		if data.type == "session_query" and data.session == session and game.phase != "idle":
			transport.send(peer, {"type": "session_status", "authority": _status()})
			transport.drop(peer, true)
			_consider(data.get("authority"))
		elif data.type == "hello":
			_join(peer, data)
		else:
			_refuse(peer, "Handshake required")
		return
	_connections[peer].seen = _now
	match data.type:
		"hello":
			_refuse(peer, "Already joined")
		"act":
			_act(peer, seat, data)
		"leave":
			if seat == host_seat:
				_error(peer, "Hand off or close the session before leaving")
			else:
				transport.drop(peer, true)
				_disconnected(peer, "")
		"seat":
			_move_seat(peer, seat, int(data.seat))
		"configure", "start", "swap", "handoff":
			if seat == host_seat:
				_manage(peer, data)
			else:
				_error(peer, "Only the host can do that")
		"handoff_ready":
			_transfer(peer, seat, data)
		"standby_ready":
			_ready(peer, seat, int(data.port))


func _join(peer: int, data: Dictionary) -> void:
	if data.has("session") and (data.session != session or data.min_epoch > epoch):
		_refuse(peer, "Session or epoch has moved")
		return
	_expire_grace()
	var seat := -1
	var token: String = data.get("token", "")
	if not token.is_empty():
		var hash := token.sha256_text()
		for i in range(4):
			if _seats[i].get("token_hash") == hash:
				seat = i
				break
		if seat < 0:
			_refuse(peer, "Return token is unknown")
			return
		if _seats[seat].peer >= 0:
			_refuse(peer, "Seat is still connected")
			return
	else:
		if host_seat < 0 and peer != _owner_peer:
			_refuse(peer, "Host is opening the lobby")
			return
		if game.phase == "match_over":
			_refuse(peer, "Match has ended")
			return
		seat = int(data.seat)
		if seat < 0:
			seat = _seats.find({})
		if seat < 0 or not _seats[seat].is_empty():
			_refuse(peer, "Lobby is full" if _seats.find({}) < 0 else "Seat is reserved")
			return
		token = _crypto.generate_random_bytes(16).hex_encode()
		if not Wire.token(token):
			_refuse(peer, "Could not create return token")
			return
		_seats[seat] = {"name": data.name, "token_hash": token.sha256_text()}
	_seats[seat].merge({"peer": peer, "grace_until": 0}, true)
	_connections[peer].seat = seat
	_connections[peer].seen = _now
	if seat == game.turn() and _paused_turn_ms >= 0:
		_turn_at = _now + _paused_turn_ms
		_paused_turn_ms = -1
	if host_seat < 0:
		host_seat = seat
		Peer.register(transport, transport.recovery_bus, session, host_seat)
	if not transport.send(peer, {"type": "welcome", "token": token, "session": session, "epoch": epoch}):
		transport.drop(peer)
		return
	_publish()


func _act(peer: int, seat: int, data: Dictionary) -> void:
	if data.revision != _revision or game.turn() != seat or _now >= _turn_at:
		_error(peer, "Turn has changed or expired")
		return
	var action: Dictionary = data.action
	if action.type == "bid":
		action.value = int(action.value)
	var result := game.act(seat, action)
	if result.is_empty():
		_error(peer, "Action is illegal")
	else:
		_advance(result, true)


func _move_seat(peer: int, seat: int, target: int) -> void:
	if game.phase != "idle" or not _seats[target].is_empty():
		_error(peer, "Choose an empty seat before starting")
		return
	_swap(seat, target)


func _swap(a: int, b: int) -> void:
	var player: Dictionary = _seats[a]
	_seats[a] = _seats[b]
	_seats[b] = player
	for seat: int in [a, b]:
		var peer: int = _seats[seat].get("peer", -1)
		if peer >= 0:
			_connections[peer].seat = seat
	if host_seat == a or host_seat == b:
		host_seat = b if host_seat == a else a
		Peer.register(transport, transport.recovery_bus, session, host_seat)
	_publish()


func _manage(peer: int, data: Dictionary) -> void:
	if data.type == "handoff":
		_offer_handoff(peer)
		return
	if game.phase != "idle":
		_error(peer, "Lobby settings are locked")
		return
	match data.type:
		"configure":
			_settings = {"name": data.name, "bot": int(data.bot), "seconds": int(data.seconds),
				"rules": data.rules.duplicate()}
			_publish()
		"swap":
			_swap(int(data.a), int(data.b))
		"start":
			var count := 0
			for player: Dictionary in _seats:
				count += int(player.get("peer", -1) >= 0)
			if count < 2:
				_error(peer, "At least two connected players are required")
			else:
				if _discovery != null:
					_discovery.close()
				_advance(game.start_match(_settings.rules, _rng.randi()))


func _advance(batch: Array[Dictionary], accepted := false) -> void:
	if batch.is_empty():
		return
	_revision += 1
	_actions += int(accepted)
	_turn_at = _now + int(_settings.seconds) * 1000 if game.turn() >= 0 else 0
	_paused_turn_ms = -1
	if game.turn() >= 0 and _seats[game.turn()].get("grace_until", 0) > _now:
		_paused_turn_ms = _turn_remaining()
	_next_hand_at = _now + BETWEEN_MS if game.phase == "between" else 0
	_publish(batch)


func _publish(batch: Array[Dictionary] = []) -> void:
	if _publishing:
		_lobby_dirty = true
		return
	_publishing = true
	_select_standby()
	if transport is Relay and host_seat >= 0:
		transport.set_authority(_status())
	var players: Array[Dictionary] = []
	for player: Dictionary in _seats:
		var status := "bot"
		if player.get("peer", -1) >= 0:
			status = "human"
		elif player.get("grace_until", 0) > 0:
			status = "grace"
		players.append({"name": player.get("name", ""), "status": status})
	var lobby := _settings.duplicate(true)
	lobby.merge({"host": host_seat, "players": players, "open": game.phase == "idle"})
	var endpoint := _standby.duplicate()
	endpoint.erase("peer")
	for seat in range(4):
		var peer: int = _seats[seat].get("peer", -1)
		if peer >= 0:
			transport.send(peer, {
				"type": "state", "revision": _revision, "lobby": lobby,
				"view": game.view(seat), "legal": game.legal(seat),
				"events": Redact.events(batch, seat), "turn_ms": _turn_remaining(),
				"standby": endpoint, "authority": _status(),
			})
	if not _standby.is_empty():
		_snapshot(_standby.peer, _standby.seat)
	_publishing = false
	if _lobby_dirty:
		_lobby_dirty = false
		_publish()


func _turn_remaining() -> int:
	return _paused_turn_ms if _paused_turn_ms >= 0 else maxi(0, _turn_at - _now)


func _disconnected(peer: int, _reason: String, departed_at: int = -1) -> void:
	if peer == _owner_peer:
		_owner_peer = -1
	if not _connections.has(peer):
		return
	var seat: int = _connections[peer].seat
	_connections.erase(peer)
	if seat >= 0:
		_seats[seat].peer = -1
		_seats[seat].grace_until = (_now if departed_at < 0 else departed_at) + GRACE_MS
		if seat == game.turn():
			_paused_turn_ms = _turn_remaining()
	if seat >= 0 and authority:
		if _offer.get("peer") == peer:
			_cancel_offer("Successor disconnected")
		_publish()


func _expire_grace() -> void:
	var changed := false
	for seat in range(4):
		var player: Dictionary = _seats[seat]
		if player.get("grace_until", 0) > 0 and _now >= player.grace_until:
			if game.phase == "idle" and seat != host_seat:
				_seats[seat] = {}
			else:
				player.grace_until = 0
			changed = true
	if changed:
		_publish()


func _error(peer: int, reason: String) -> void:
	transport.send(peer, {"type": "error", "reason": reason})


func _refuse(peer: int, reason: String, departed_at: int = -1) -> void:
	transport.send(peer, {"type": "refused", "reason": reason})
	_disconnected(peer, reason, departed_at)
	transport.drop(peer, true)


func _offer_handoff(peer: int) -> void:
	if transport is Relay and not transport.can_delegate():
		_error(peer, "Relay handoff limit reached")
		return
	if not _offer.is_empty():
		_error(peer, "Host handoff already pending")
		return
	var next_peer: int = _standby.peer if not _standby.is_empty() else _next_peer()
	if next_peer < 0:
		_error(peer, "No connected successor")
		return
	_offer_number += 1
	_offer = {"peer": next_peer, "until": _now + Wire.HANDSHAKE_MS, "id": _offer_number}
	transport.send(next_peer, {"type": "handoff_offer", "offer": _offer_number})


func _cancel_offer(reason: String) -> void:
	var old_peer: int = _seats[host_seat].get("peer", -1)
	if old_peer >= 0:
		_error(old_peer, reason)
	transport.send(_offer.peer, {"type": "handoff_cancel", "offer": _offer.id})
	_offer = {}


func _transfer(peer: int, seat: int, data: Dictionary) -> void:
	if _offer.get("peer") != peer or _offer.id != data.offer or _now >= _offer.until:
		_error(peer, "No active handoff offer")
		return
	var address := transport.address_of(peer)
	if address.is_empty() != (data.port == 0):
		_error(peer, "Invalid successor endpoint")
		return
	if epoch >= Wire.MAX_EPOCH:
		_cancel_offer("Session epoch limit reached")
		return
	if not _snapshot(peer, seat):
		_cancel_offer("Session save is too large to hand off")
		return
	# Stop acting before sending the authority-only save. Keep polling to flush TCP.
	authority = false
	if not transport.send(peer, {"type": "promote", "offer": _offer.id, "epoch": epoch + 1}):
		authority = true
		_cancel_offer("Could not send authority save")
		_publish()
		return
	_clear_probes()
	transport.stop_accepting()
	if _discovery != null:
		_discovery.close()
	var endpoint := Peer.address(transport, seat) if transport is Relay \
		else {"kind": "lan", "address": address, "port": data.port}
	var redirect := endpoint.merged({"type": "redirect", "epoch": epoch + 1})
	for other: int in _connections.keys():
		if other != peer and _connections[other].seat >= 0:
			transport.send(other, redirect)
		transport.drop(other, true)


func _live_match() -> bool:
	return game.phase != "idle" and game.phase != "match_over"


func _next_peer() -> int:
	for offset in range(1, 4):
		var seat := (host_seat + offset) % 4
		var peer: int = _seats[seat].get("peer", -1)
		if peer >= 0 and (not transport is TCP or not transport.address_of(peer).is_empty()):
			return peer
	return -1


func _select_standby() -> void:
	var next: Dictionary = {}
	if _live_match() and (not transport is Relay or transport.can_delegate()):
		for offset in range(1, 4):
			var seat := (host_seat + offset) % 4
			var peer: int = _seats[seat].get("peer", -1)
			if peer >= 0 and _connections[peer].has("endpoint"):
				next = _connections[peer].endpoint.merged({"peer": peer})
				break
		# A disconnected replica can promote its last copy by one epoch.
		if not _standby.is_empty() and _standby != next \
				and (not transport is Relay or transport.online()):
			epoch = mini(epoch + 2, Wire.MAX_EPOCH)
	_standby = next


func _ready(peer: int, seat: int, port: int) -> void:
	var endpoint := Peer.address(transport, seat) if transport is Relay \
		else {"seat": seat, "kind": "lan", "address": transport.address_of(peer), "port": port}
	if seat == host_seat or not _live_match() or not Peer.endpoint(endpoint, not transport is TCP,
			transport.room if transport is Relay else ""):
		return
	if _connections[peer].get("endpoint") == endpoint:
		return
	_connections[peer].endpoint = endpoint
	_known_peers[seat] = endpoint
	_publish()


func _snapshot(peer: int, seat: int) -> bool:
	var data := {"type": "standby", "seat": seat, "save": to_dict()}
	if transport is Relay:
		data.proof = transport.grant(peer, epoch + 1, seat)
		if data.proof.is_empty():
			return false
	return transport.send(peer, data)


func _status() -> Dictionary:
	return Peer.address(transport, host_seat).merged({
		"session": session, "epoch": epoch, "actions": _actions,
	})


func _consider(candidate: Variant) -> void:
	if Peer.status(candidate, session, not transport is TCP, transport.room if transport is Relay else "") \
			and Peer.newer(candidate, _status()) \
			and (_winner.is_empty() or Peer.newer(candidate, _winner)):
		_winner = candidate


func _relay_closed() -> void:
	authority = false
	transport.stop_accepting()
	if _owner_peer >= 0:
		_refuse(_owner_peer, "Internet table expired")


func _relay_restored() -> void:
	if _live_match():
		_resume_until = _now + Peer.CHECK_MS


func _poll_probes() -> void:
	for key: String in _probes.keys():
		var probe: Dictionary = _probes[key]
		var link: Local = probe.link
		link.poll(_now)
		if not probe.replies.is_empty():
			var data: Dictionary = probe.replies[0]
			if data.get("type") == "session_status":
				_consider(data.get("authority"))
			elif data.get("type") == "session_hint" \
					and Peer.status(data.get("authority"), session, not transport is TCP):
				var hint: Dictionary = data.authority
				if hint.seat != host_seat:
					_hints[hint.seat] = hint
		if not probe.replies.is_empty() or link.drained() or _now >= probe.until:
			link.close()
			_probes.erase(key)
	if not _winner.is_empty() or _now < _probe_at:
		return
	_probe_at = _now + PROBE_RETRY_MS
	var query := {"type": "session_query", "session": session}
	if _resume_until == 0:
		query.authority = _status()
	for endpoint: Dictionary in _known_peers.values() + _hints.values():
		var key := "%d:%s:%d" % [endpoint.seat, endpoint.address, endpoint.port]
		if endpoint.seat == host_seat or _probes.has(key) or not Peer.endpoint(endpoint, not transport is TCP):
			continue
		var link := Peer.connect_link(endpoint, transport.recovery_bus, session)
		if link != null:
			var replies: Array[Dictionary] = []
			var weak_link: WeakRef = weakref(link)
			link.connected.connect(func(peer: int) -> void: weak_link.get_ref().send(peer, query), CONNECT_ONE_SHOT)
			link.received.connect(func(_peer: int, data: Dictionary) -> void: replies.append(data), CONNECT_ONE_SHOT)
			_probes[key] = {"link": link, "until": _now + Peer.CHECK_MS, "replies": replies}


func _clear_probes() -> void:
	for probe: Dictionary in _probes.values():
		probe.link.close()
	_probes.clear()


func _yield_authority() -> void:
	authority = false
	_resume_until = 0
	_clear_probes()
	transport.stop_accepting()
	if _discovery != null:
		_discovery.close()
	var message := {"type": "session_moved", "authority": _winner}
	_winner = {}
	for peer: int in _connections.keys():
		if _connections[peer].seat >= 0:
			transport.send(peer, message)
		transport.drop(peer, true)
