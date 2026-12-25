extends RefCounted

signal lobby_changed(lobby: Dictionary)
signal events(list: Array)
signal your_turn(legal: Array)
signal peer_changed(players: Array)
signal error(reason: String)
signal handoff_offered
signal promoted(host: RefCounted)
signal redirected(address: String, port: int)
signal redirected_endpoint(endpoint: Dictionary)
signal host_changed(name: String)

const Net = preload("res://net/net.gd")
const Wire = preload("res://net/protocol.gd")
const Local = preload("res://net/transport_local.gd")
const TCP = preload("res://net/transport_tcp.gd")
const Relay = preload("res://net/transport_relay.gd")
const RelayCrypto = preload("res://net/relay_crypto.gd")
const Peer = preload("res://net/session_peer.gd")
const Host = preload("res://net/session_host.gd")
const RETRY_MS := 750
const RECOVERY_MS := 30000
const RELAY_TAKEOVER_MS := 1500
const RELAY_HANDSHAKE_MS := 10000

var transport: Local
var token := ""
var lobby: Dictionary = {}
var view: Dictionary = {}
var legal: Array = []
var revision := -1
var turn_ms := 0
var joined := false
var epoch := 0
var _hello: Dictionary = {}
var _now := 0
var _seen := 0
var _offer := 0
var _prepared: Local
var _leaving := false
var _session := ""
var _changed := false
var _seat := -1
var _last_host_seat := -1
var _host_status: Dictionary = {}
var _standby: Dictionary = {}
var _standby_listener: Local
var _standby_save: Dictionary = {}
var _recover_at := 0
var _attempt_at := 0
var _min_epoch := 0
var _redirect_epoch := 0
var _bus: Dictionary = {}
var _relay_invitation := ""
var _relay_ready := false
var _standby_proof: Dictionary = {}
var _relay_handoff := false


func join(link: Local, name: String, seat: int = -1, now: int = -1) -> void:
	_session = ""
	epoch = 0
	_last_host_seat = -1
	_min_epoch = 0
	_redirect_epoch = 0
	_open(link, {"type": "hello", "version": Wire.VERSION, "name": name, "seat": seat}, now)


func resume(link: Local, return_token: String, now: int = -1) -> void:
	if return_token != token:
		_session = ""
		epoch = 0
		_last_host_seat = -1
		_redirect_epoch = 0
	_min_epoch = _redirect_epoch
	_redirect_epoch = 0
	_open(link, _resume_hello(return_token), now)


func _resume_hello(return_token: String) -> Dictionary:
	var hello := {"type": "hello", "version": Wire.VERSION, "token": return_token}
	if not _session.is_empty():
		hello.merge({"session": _session, "min_epoch": maxi(epoch, _min_epoch)})
	return hello


func connect_code(code: String, name: String, seat: int = -1, return_token: String = "") -> Error:
	var endpoint := Net.decode_code(code)
	if endpoint.is_empty():
		return connect_relay(code, name, seat, return_token)
	var link := TCP.new()
	var result := link.connect_to(endpoint.address, endpoint.port)
	if result == OK:
		if return_token.is_empty():
			join(link, name, seat)
		else:
			resume(link, return_token)
	return result


func connect_relay(code: String, name: String, seat: int = -1, return_token: String = "") -> Error:
	var link := Relay.new()
	var result := link.connect_code(code)
	if result == OK:
		if return_token.is_empty():
			join(link, name, seat)
		else:
			resume(link, return_token)
	return result


func recovery_endpoint() -> Dictionary:
	var relay := Peer.relay(transport)
	if relay != null and not _session.is_empty():
		return {"kind": "relay", "room": relay.room, "session": _session, "epoch": epoch}
	if _standby.is_empty():
		return {}
	return {"kind": "lan", "address": _standby.address, "port": _standby.port,
		"session": _session, "epoch": epoch}


func recover(return_token: String, endpoint: Dictionary, now: int = -1, code: String = "") -> Error:
	if not Wire.token(return_token) or not Wire.token(endpoint.get("session")) \
			or not Wire.integer(endpoint.get("epoch"), 1, Wire.MAX_EPOCH - 1):
		return ERR_INVALID_PARAMETER
	if endpoint.get("kind") == "relay":
		var invite := code if not code.is_empty() else _relay_invitation
		var secret := RelayCrypto.read_code(invite)
		if secret.is_empty() or RelayCrypto.new().room(secret) != endpoint.get("room"):
			return ERR_INVALID_PARAMETER
		var link := Relay.new()
		var result := link.connect_code(invite)
		if result == OK:
			close()
			token = return_token
			_session = endpoint.session
			epoch = int(endpoint.epoch)
			_min_epoch = epoch
			_last_host_seat = -1
			_attach(link, _resume_hello(token), now)
		return result
	if endpoint.get("kind", "lan") != "lan" or not endpoint.get("address") is String or not Net.private_ipv4(endpoint.address) \
			or not Wire.integer(endpoint.get("port"), 1, 65535):
		return ERR_INVALID_PARAMETER
	close()
	_now = Time.get_ticks_msec() if now < 0 else now
	token = return_token
	_session = endpoint.session
	epoch = int(endpoint.epoch)
	_last_host_seat = -1
	_min_epoch = epoch + 1
	_standby = {"address": endpoint.address, "port": int(endpoint.port)}
	_recover_at = maxi(1, _now)
	_attempt_at = _recover_at
	return OK


func poll(now: int = -1) -> void:
	_now = Time.get_ticks_msec() if now < 0 else now
	if joined and not transport is Relay and not transport.owner_link \
			and not _standby.is_empty() and _now >= _seen + Wire.SILENCE_MS:
		_lost_host("Host timed out")
	if transport != null:
		transport.poll(_now)
	if _standby_listener != null:
		_standby_listener.poll(_now)
	if transport is Relay:
		if not joined and _recover_at == 0 and _now - _seen >= RELAY_HANDSHAKE_MS:
			_stop("Internet table is unavailable")
	elif transport != null and (not joined or not transport.owner_link) \
			and _now - _seen >= (Wire.SILENCE_MS if joined else Wire.HANDSHAKE_MS):
		_lost_host("Host timed out" if joined else "Handshake timed out")
	if _recover_at > 0 and not joined:
		_recover()


func choose_seat(seat: int) -> bool:
	return _send({"type": "seat", "seat": seat})


func swap(a: int, b: int) -> bool:
	return _send({"type": "swap", "a": a, "b": b})


func configure(name: String, bot: int, seconds: int, rules: Dictionary) -> bool:
	return _send({"type": "configure", "name": name, "bot": bot, "seconds": seconds, "rules": rules})


func start() -> bool:
	return _send({"type": "start"})


func act(action: Dictionary) -> bool:
	return _send({"type": "act", "revision": revision, "action": action})


func leave() -> void:
	if view.get("seat", -1) != lobby.get("host", -1):
		_clear_standby()
	_leaving = _send({"type": "leave"})


func close() -> void:
	if joined and _seat == _standby.get("seat") and not _leaving:
		leave()
	if _leaving:
		var old := transport
		_detach(true)
		old.poll(_now)
	_stop("")


func handoff() -> bool:
	return _send({"type": "handoff"})


func accept_handoff(listener: Local) -> bool:
	if _offer == 0 or _prepared != null or _relay_handoff:
		return false
	if transport is Relay:
		_relay_handoff = _send({"type": "handoff_ready", "offer": _offer, "port": 0})
		return _relay_handoff
	if listener == null:
		return false
	var port: int = listener.port if listener is TCP else 0
	if (transport is TCP and port == 0) or (not transport is TCP and listener is TCP):
		return false
	if not _send({"type": "handoff_ready", "offer": _offer, "port": port}):
		return false
	_prepared = listener
	return true


func _open(link: Local, hello: Dictionary, now: int) -> void:
	_stop("")
	_attach(link, hello, now)


func _attach(link: Local, hello: Dictionary, now: int) -> void:
	if link == null or not Wire.request(hello):
		error.emit("Invalid connection parameters")
		return
	_now = Time.get_ticks_msec() if now < 0 else now
	_seen = _now
	_hello = hello
	transport = link
	_bus = link.recovery_bus
	var internet := Peer.relay(link)
	if internet != null:
		_relay_invitation = internet.invitation
		if link is Relay:
			link.expect(_session, _min_epoch)
	transport.connected.connect(_connected)
	transport.received.connect(_received)
	transport.disconnected.connect(_disconnected)
	transport.fault.connect(_fault)


func _connected(peer: int) -> void:
	if peer == Local.SERVER:
		if transport is Relay and not token.is_empty() and not _session.is_empty():
			_hello = _resume_hello(token)
			_seen = _now
		transport.send(peer, _hello)


func _send(message: Dictionary) -> bool:
	return joined and Wire.request(message) and transport.send(Local.SERVER, message)


func _received(peer: int, data: Dictionary) -> void:
	if peer != Local.SERVER:
		return
	_seen = _now
	match data.get("type"):
		"welcome":
			if not joined and Wire.token(data.get("token")) and Wire.token(data.get("session")) \
					and Wire.integer(data.get("epoch"), maxi(1, maxi(epoch, _min_epoch)), Wire.MAX_EPOCH) \
					and (_session.is_empty() or data.session == _session):
				token = data.token
				_changed = _changed or (epoch > 0 and data.epoch > epoch)
				epoch = int(data.epoch)
				_session = data.session
				joined = true
				_recover_at = 0
				return
		"refused", "error":
			if data.get("reason") is String:
				if data.type == "refused":
					if joined:
						_stop(data.reason)
					elif transport is Relay and _recover_at == 0:
						_stop(data.reason)
					else:
						_lost_host(data.reason)
				else:
					_leaving = false
					error.emit(data.reason)
				return
		"ping":
			if joined:
				_send({"type": "pong"})
				return
		"state":
			if joined and _valid_state(data):
				_state(data)
				return
		"handoff_offer":
			if joined and Wire.integer(data.get("offer"), 1, 2147483647):
				_offer = int(data.offer)
				handoff_offered.emit()
				if transport is Relay and not _relay_handoff:
					accept_handoff(null)
				return
		"handoff_cancel":
			if joined and data.get("offer") == _offer:
				_clear_offer()
				return
		"promote":
			if joined and (_prepared != null or _relay_handoff) and data.get("offer") == _offer \
					and data.get("epoch") == epoch + 1 and not _standby_save.is_empty():
				_promote(true)
				return
		"redirect":
			if joined and _valid_redirect(data):
				if data.get("kind") == "relay":
					_follow_relay(data)
				else:
					_redirect_epoch = int(data.epoch)
					_stop("")
					redirected.emit(data.address, int(data.port))
				return
		"session_moved":
			if joined and _valid_authority(data.get("authority")) \
					and Peer.newer(data.authority, _host_status):
				_follow(data.authority)
				return
		"standby":
			if joined and data.get("seat", -2) == _seat and data.get("save") is Dictionary \
					and data.save.get("session") == _session and data.save.get("epoch") == epoch \
					and data.save.get("game") is Dictionary:
				if not _leaving and (_standby.get("seat") == _seat or _prepared != null or _relay_handoff):
					if transport is Relay:
						if not data.get("proof") is Dictionary:
							return
						_standby_proof = data.proof
					_standby_save = data.save
				return
	_stop("Invalid host message")


func _valid_state(data: Dictionary) -> bool:
	return data.get("lobby") is Dictionary and data.lobby.get("players") is Array \
		and data.lobby.players.size() == 4 and Wire.integer(data.lobby.get("host"), 0, 3) \
		and data.lobby.players[data.lobby.host] is Dictionary \
		and Wire.valid_name(data.lobby.players[data.lobby.host].get("name")) and data.get("view") is Dictionary \
		and Wire.integer(data.view.get("seat"), 0, 3) and data.get("legal") is Array \
		and data.get("events") is Array and Wire.integer(data.get("revision"), 0, 2147483647) \
		and Wire.integer(data.get("turn_ms"), 0, 180000) and data.get("standby") is Dictionary \
		and (data.standby.is_empty() or (Wire.integer(data.standby.get("seat"), 0, 3) \
			and _valid_endpoint(data.standby))) and _valid_authority(data.get("authority")) \
		and data.authority.epoch >= epoch and data.authority.seat == data.lobby.host


func _valid_redirect(data: Dictionary) -> bool:
	return data.get("epoch") == epoch + 1 and _valid_endpoint(data)


func _valid_endpoint(data: Dictionary) -> bool:
	var internet := Peer.relay(transport)
	if internet != null:
		return data.get("kind") == "relay" and data.get("room") == internet.room
	return data.get("kind", "lan") == "lan" and data.get("address") is String and (
		(data.address.is_empty() and data.get("port") == 0 and not transport is TCP)
		or (Net.private_ipv4(data.address) and Wire.integer(data.get("port"), 1, 65535)))


func _valid_authority(data: Variant) -> bool:
	var local := not transport is TCP
	if transport.owner_link and data is Dictionary:
		local = data.get("address") == ""
	var internet := Peer.relay(transport)
	return Peer.status(data, _session, local, internet.room if internet != null else "")


func _follow(winner: Dictionary) -> void:
	if winner.get("kind") == "relay":
		_follow_relay(winner)
		return
	_stop("")
	_changed = true
	_standby = winner
	_min_epoch = int(winner.epoch)
	_recover_at = maxi(1, _now)
	_attempt_at = _recover_at
	redirected.emit(winner.address, winner.port)


func _follow_relay(endpoint: Dictionary) -> void:
	var internet := Peer.relay(transport)
	var link: Local = transport if transport is Relay else internet.new_client()
	_min_epoch = int(endpoint.epoch)
	_changed = true
	_clear_standby()
	_standby = {}
	_recover_at = maxi(1, _now)
	joined = false
	legal = []
	your_turn.emit([])
	if link == transport:
		internet.expect(_session, _min_epoch)
		internet.drop(Local.SERVER)
	else:
		_detach()
		_attach(link, _resume_hello(token), _now)
	redirected_endpoint.emit({"kind": "relay", "room": endpoint.room, "session": _session,
		"epoch": _min_epoch})


func _state(data: Dictionary) -> void:
	var lobby_updated: bool = lobby != data.lobby
	var players_updated: bool = lobby.get("players") != data.lobby.players
	var turn_updated: bool = revision != data.revision or legal != data.legal
	_seat = int(data.view.seat)
	if _standby.get("seat") != data.standby.get("seat") or epoch != data.authority.epoch:
		_standby_save = {}
		_standby_proof = {}
	epoch = int(data.authority.epoch)
	if transport is Relay:
		transport.expect(_session, epoch)
	_host_status = data.authority
	_standby = data.standby
	lobby = data.lobby
	view = data.view
	revision = int(data.revision)
	turn_ms = int(data.turn_ms)
	legal = data.legal
	if _standby_listener == null and not _relay_ready and not transport.owner_link \
			and view.phase not in ["idle", "match_over"]:
		_prepare_standby()
	if _last_host_seat != lobby.host and (_changed or (_last_host_seat >= 0 and view.phase != "idle")):
		host_changed.emit(lobby.players[lobby.host].name)
	_changed = false
	_last_host_seat = lobby.host
	if lobby_updated:
		lobby_changed.emit(lobby.duplicate(true))
	if players_updated:
		peer_changed.emit(lobby.players.duplicate(true))
	if not data.events.is_empty():
		events.emit(data.events.duplicate(true))
	if turn_updated:
		your_turn.emit(legal.duplicate(true))


func _prepare_standby() -> void:
	if _leaving:
		return
	if transport is Relay:
		_relay_ready = _send({"type": "standby_ready", "port": 0})
		return
	if _standby_listener == null:
		if transport is TCP:
			var listener := TCP.new()
			if listener.listen(transport.address) != OK:
				return
			_standby_listener = listener
		else:
			_standby_listener = Local.new()
	Peer.register(_standby_listener, _bus, _session, _seat)
	_standby_listener.received.connect(_answer_query)
	var port: int = _standby_listener.port if _standby_listener is TCP else 0
	_send({"type": "standby_ready", "port": port})


func _answer_query(peer: int, data: Dictionary) -> void:
	if joined and not _host_status.is_empty() and Wire.request(data) \
			and data.type == "session_query" and data.session == _session:
		_standby_listener.send(peer, {"type": "session_hint", "authority": _host_status})
	_standby_listener.drop(peer, true)


func _promote(planned: bool) -> void:
	var listener := _prepared if planned else _standby_listener
	if transport is Relay:
		listener = transport.successor(_standby_proof)
		if listener == null:
			_stop("Could not verify relay successor")
			return
	if planned:
		_prepared = null
	if listener == _standby_listener:
		listener.received.disconnect(_answer_query)
		_standby_listener = null
	var save := _standby_save
	save.host_seat = _seat
	save.epoch = epoch + 1
	if not _host_status.is_empty():
		var endpoint := _host_status.duplicate()
		endpoint.erase("actions")
		endpoint.erase("epoch")
		endpoint.erase("session")
		save.peers.append(endpoint)
	listener.recovery_bus = _bus
	var host := Host.from_dict(save, listener, _now)
	if host == null:
		listener.close()
		_stop("Invalid authority save")
		return
	_min_epoch = host.epoch
	_open(host.owner_link(), _resume_hello(token), _now)
	promoted.emit(host)


func _clear_offer() -> void:
	_offer = 0
	_relay_handoff = false
	if _prepared != null:
		_prepared.close()
		_prepared = null


func _fault(peer: int, reason: String) -> void:
	if peer == Local.SERVER:
		_lost_host(reason)


func _disconnected(peer: int, reason: String) -> void:
	if peer == Local.SERVER:
		_lost_host("" if _leaving else reason)


func _lost_host(reason: String) -> void:
	if transport != null and transport.owner_link and Peer.relay(transport) != null:
		_stop(reason)
		return
	if transport is Relay and not _leaving:
		if not transport._enabled:
			_stop(reason)
		elif not _session.is_empty():
			joined = false
			_relay_ready = false
			legal = []
			your_turn.emit([])
			if _recover_at == 0:
				_recover_at = maxi(1, _now + RELAY_TAKEOVER_MS)
		return
	if _leaving or (_standby.is_empty() and _recover_at == 0):
		_stop(reason)
		return
	_detach()
	if joined:
		joined = false
		legal = []
		your_turn.emit([])
	if _recover_at == 0:
		_recover_at = maxi(_now, _seen + Wire.SILENCE_MS)
		_attempt_at = _recover_at
		_min_epoch = epoch + 1


func _recover() -> void:
	if _now < _recover_at:
		return
	if _standby.get("seat") == _seat and not _standby_save.is_empty() \
			and (_standby_listener != null or (transport is Relay and transport.can_promote(_standby_proof))):
		_promote(false)
		return
	if _now >= _recover_at + RECOVERY_MS:
		_stop("New host is unreachable")
		return
	if transport != null or _now < _attempt_at:
		return
	_attempt_at = _now + RETRY_MS
	if _standby.is_empty():
		return
	var link := Peer.connect_link(_standby, _bus, _session)
	if link != null:
		_attach(link, _resume_hello(token), _now)


func _clear_standby() -> void:
	_standby_save = {}
	_standby_proof = {}
	_relay_ready = false
	if _standby_listener != null:
		_standby_listener.close()
		_standby_listener = null


func _detach(flush: bool = false) -> void:
	if transport != null:
		var old := transport
		transport = null
		old.connected.disconnect(_connected)
		old.received.disconnect(_received)
		old.disconnected.disconnect(_disconnected)
		old.fault.disconnect(_fault)
		if flush:
			old.drop(Local.SERVER, true)
			if old is Relay:
				old.close()
		else:
			old.close()


func _stop(reason: String) -> void:
	_clear_offer()
	_clear_standby()
	_standby = {}
	_host_status = {}
	_changed = false
	_recover_at = 0
	_detach()
	var was_joined := joined
	joined = false
	_leaving = false
	lobby = {}
	view = {}
	revision = -1
	legal = []
	turn_ms = 0
	if was_joined:
		peer_changed.emit([])
		your_turn.emit([])
	if not reason.is_empty():
		error.emit(reason)
