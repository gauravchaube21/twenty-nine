extends "res://net/transport_local.gd"

signal authority_seen(status: Dictionary)
signal socket_restored
signal room_closed

const Net = preload("res://net/net.gd")
const Security = preload("res://net/relay_crypto.gd")
const SUBPROTOCOL := "twentynine-relay-v1"
const HEADER := [0x54, 0x39, 1, 1]
const PING := "T9/1 ping"
const PONG := "T9/1 pong"
const PING_MS := 5000
const DEAD_MS := 14000
const OPEN_MS := 5000
const MAX_PACKET := 32768
const SERVER_ID := 0

static var frames_sent := 0
static var upgrade_attempts := 0
static var keepalives_sent := 0

var room := ""
var invitation := ""
var rejected_frames := 0
var _security := Security.new()
var _secret := PackedByteArray()
var _bootstrap := PackedByteArray()
var _identity: CryptoKey
var _public_key := ""
var _proof: Dictionary = {}
var _status: Dictionary = {}
var _serving := false
var _creating := false
var _enabled := false
var _socket: WebSocketPeer
var _was_online := false
var _socket_id := SERVER_ID
var _server_id := SERVER_ID
var _peers: Dictionary = {}
var _present: Dictionary = {}
var _control_seen: Dictionary = {}
var _control_number := 0
var _challenge := ""
var _seek_at := 0
var _seek_needed := false
var _next_open := 0
var _retry := 500
var _open_at := 0
var _ping_at := 0
var _last_pong := 0
var _now := 0
var _wanted_session := ""
var _min_epoch := 1
var _retire_at := 0
var _grant_cache: Dictionary = {}


func listen() -> Error:
	if Net.relay_address().is_empty():
		return ERR_UNCONFIGURED
	if not _make_identity():
		return FAILED
	var salt := _security.random(16).hex_encode()
	if not Wire.token(salt):
		return FAILED
	_proof = {"root": _public_key, "salt": salt, "chain": []}
	_serving = true
	_creating = true
	_configure(Security.invitation(_public_key, salt))
	return OK


func connect_code(code: String) -> Error:
	var secret := Security.read_code(code)
	if secret.is_empty():
		return ERR_INVALID_PARAMETER
	if Net.relay_address().is_empty():
		return ERR_UNCONFIGURED
	if not _make_identity():
		return FAILED
	_configure(secret)
	return OK


func expect(session_id: String, minimum_epoch: int) -> void:
	_wanted_session = session_id
	_min_epoch = maxi(1, minimum_epoch)


func new_client() -> RefCounted:
	var link: RefCounted = load("res://net/transport_relay.gd").new()
	if not link._make_identity():
		return null
	link._configure(_secret)
	return link


func successor(proof: Dictionary) -> RefCounted:
	if proof.is_empty() or not proof.get("chain") is Array or proof.chain.is_empty() \
			or not proof.chain[-1] is Array or proof.chain[-1].is_empty() or proof.chain[-1][0] != _public_key:
		return null
	var link: RefCounted = load("res://net/transport_relay.gd").new()
	link._identity = _identity
	link._public_key = _public_key
	link._proof = proof
	link._serving = true
	link._configure(_secret)
	return link


func grant(peer: int, epoch: int, seat: int) -> Dictionary:
	if not online() or not _peers.has(peer) or not can_delegate():
		return {}
	var public_key: String = _peers[peer].public_key
	var cached: Dictionary = _grant_cache.get(seat, {})
	if cached.get("epoch") != epoch or cached.get("key") != public_key:
		var proof := _proof.duplicate(true)
		proof.chain.append(_security.delegation(_identity, room, _status.session, public_key, epoch, seat, _socket_id))
		cached = {"epoch": epoch, "key": public_key, "proof": proof}
		_grant_cache[seat] = cached
	return cached.proof


func set_authority(status: Dictionary) -> void:
	var announce: bool = _status.is_empty() or _status.get("epoch") != status.epoch
	_status = status
	if announce:
		_announce()


func online() -> bool:
	return _socket_id != SERVER_ID


func can_promote(proof: Dictionary) -> bool:
	return online() and _server_id == SERVER_ID and proof.get("chain") is Array \
		and not proof.chain.is_empty() and _issuers_have_left(proof.chain)


func _issuers_have_left(chain: Array) -> bool:
	for grant: Variant in chain:
		if not grant is Array or grant.size() != 5 or not grant[3] is String:
			return false
		var issuer := int(grant[3])
		if issuer == _socket_id or _present.has(issuer):
			return false
	return true


func can_delegate() -> bool:
	return _proof.get("chain", []).size() < Security.MAX_CHAIN


func _make_identity() -> bool:
	_identity = _security.identity()
	if _identity == null:
		return false
	_public_key = _identity.save_to_string(true)
	return not _public_key.is_empty()


func _configure(secret: PackedByteArray) -> void:
	_secret = secret
	_bootstrap = _security.bootstrap(secret)
	room = _security.room(secret)
	invitation = Security.show_code(secret)
	_enabled = true


func attach_local() -> RefCounted:
	var link := super.attach_local()
	if link != null:
		link.relay_context = self
	return link


func send(peer: int, message: Dictionary) -> bool:
	if peer in _links:
		return super.send(peer, message)
	var remote := _server_id if peer == SERVER else peer
	return _send_pair(remote, message)


func _send_pair(remote: int, message: Dictionary) -> bool:
	var channel: Dictionary = _peers.get(remote, {})
	if channel.is_empty():
		return false
	var bytes := Wire.encode(message)
	if bytes.is_empty():
		return false
	var counter: int = channel.sent + 1
	if not _put(remote, _security.seal(channel.key, "pair", room, _socket_id, remote, counter, bytes)):
		return false
	channel.sent = counter
	return true


func drop(peer: int, flush: bool = false) -> void:
	if peer in _links or (peer == SERVER and _pipe != null):
		super.drop(peer, flush)
		return
	var remote := _server_id if peer == SERVER else peer
	if _peers.has(remote):
		if flush:
			_send_pair(remote, {"type": "_close"})
		_forget(remote, "Connection closed")


func drained() -> bool:
	return super.drained() and _peers.is_empty() and not _enabled


func stop_accepting() -> void:
	super.stop_accepting()
	_retire_at = _now + 250


func close() -> void:
	_enabled = false
	super.close()
	_offline("Connection closed")


func poll(now: int) -> void:
	_now = now
	super.poll(now)
	if not _enabled:
		return
	if _socket == null:
		if _retire_at > 0:
			close()
		elif _now >= _next_open:
			_open_socket()
		return
	var socket := _socket
	socket.poll()
	if _retire_at > 0 and _now >= _retire_at:
		close()
		return
	match socket.get_ready_state():
		WebSocketPeer.STATE_CLOSED:
			var code := socket.get_close_code()
			if code == 4000:
				_enabled = false
				room_closed.emit()
			_offline("Room expired" if code == 4000 else "Relay connection closed")
			return
		WebSocketPeer.STATE_CONNECTING:
			if _now >= _open_at + OPEN_MS:
				_offline("Relay connection timed out")
			return
		WebSocketPeer.STATE_OPEN:
			for i in range(MAX_PENDING):
				if _socket != socket or socket.get_available_packet_count() == 0:
					break
				var packet := socket.get_packet()
				if socket.was_string_packet():
					if packet.get_string_from_ascii() == PONG:
						_last_pong = _now
				else:
					_receive_frame(packet)
	if _socket != socket:
		return
	if _now >= _last_pong + DEAD_MS:
		_offline("Relay heartbeat timed out")
	elif _now >= _ping_at and socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		if socket.send_text(PING) == OK:
			keepalives_sent += 1
		_ping_at = _now + PING_MS
	if _seek_needed and _socket_id != SERVER_ID and _now >= _seek_at:
		_seek()


func _open_socket() -> void:
	var base := Net.relay_address()
	if base.is_empty():
		_enabled = false
		return
	_socket = WebSocketPeer.new()
	_socket.supported_protocols = PackedStringArray([SUBPROTOCOL])
	if _creating:
		_socket.handshake_headers = PackedStringArray(["Authorization: Bearer " + Net.relay_key()])
	_socket.inbound_buffer_size = Wire.MAX_QUEUE
	_socket.outbound_buffer_size = Wire.MAX_QUEUE
	_socket.max_queued_packets = MAX_PENDING
	_open_at = _now
	_last_pong = _now
	_ping_at = _now + PING_MS
	var tls := TLSOptions.client() if base.begins_with("wss://") else null
	var operation := "create" if _creating else "join"
	if _socket.connect_to_url(base + "/v1/" + operation + "/" + room, tls) == OK:
		upgrade_attempts += 1
	else:
		_offline("Could not open relay socket")


func _offline(reason: String) -> void:
	var socket := _socket
	_socket = null
	_socket_id = SERVER_ID
	_control_seen.clear()
	_present.clear()
	_grant_cache.clear()
	_challenge = ""
	if socket != null:
		socket.close()
	for peer: int in _peers.keys():
		_forget(peer, reason)
	_next_open = _now + _retry
	_retry = mini(4000, _retry * 2)


func _forget(remote: int, reason: String) -> void:
	if not _peers.erase(remote):
		return
	if not _serving and remote == _server_id:
		_server_id = SERVER_ID
		_ended(SERVER, reason)
		_seek_needed = true
		_seek_at = _now + 400
	elif _serving:
		_ended(remote, reason)


func _put(target: int, bytes: PackedByteArray) -> bool:
	if bytes.is_empty() or bytes.size() + 12 > MAX_PACKET or _socket_id == SERVER_ID \
			or _socket == null or _socket.get_current_outbound_buffered_amount() > Wire.MAX_QUEUE - MAX_PACKET:
		return false
	var packet := PackedByteArray(HEADER)
	packet.resize(8)
	_write_id(packet, 4, target)
	packet.append_array(bytes)
	if _socket.send(packet) != OK:
		return false
	frames_sent += 1
	return true


static func _write_id(packet: PackedByteArray, offset: int, id: int) -> void:
	for i in range(4):
		packet[offset + i] = (id >> ((3 - i) * 8)) & 255


static func _id(packet: PackedByteArray, offset: int) -> int:
	var id := 0
	for i in range(4):
		id = (id << 8) | packet[offset + i]
	return id


func _receive_frame(packet: PackedByteArray) -> void:
	if packet.size() < 8 or packet.size() > MAX_PACKET or packet[0] != HEADER[0] \
			or packet[1] != HEADER[1] or packet[2] != HEADER[2]:
		return
	var remote := _id(packet, 4)
	if remote == SERVER_ID:
		return
	if packet.size() == 8:
		if packet[3] == 2 and _socket_id == SERVER_ID and _socket.get_selected_protocol() == SUBPROTOCOL:
			_socket_id = remote
			_creating = false
			_retry = 500
			if _serving:
				if _was_online:
					socket_restored.emit()
				_announce()
			else:
				_seek()
			_was_online = true
		elif packet[3] == 3:
			_present[remote] = true
		elif packet[3] == 4:
			_present.erase(remote)
			_control_seen.erase(remote)
			_forget(remote, "Peer left the relay")
			if not _serving and _server_id == SERVER_ID:
				_seek_needed = true
				_seek_at = _now + 400
		return
	if not _present.has(remote) or packet[3] != 1 or packet.size() < 12 + Security.OVERHEAD + 16 \
			or _socket_id == SERVER_ID or remote == _socket_id:
		return
	var target := _id(packet, 8)
	if target != SERVER_ID and target != _socket_id:
		rejected_frames += 1
		return
	var frame := packet.slice(12)
	var counter := frame.decode_u64(0)
	if counter <= 0:
		rejected_frames += 1
		return
	var channel: Dictionary = _peers.get(remote, {})
	if target == _socket_id and not channel.is_empty() and counter == channel.read + 1:
		var bytes := _security.open(channel.key, "pair", room, remote, target, frame)
		if not bytes.is_empty():
			channel.read = counter
			if Wire.decode(bytes).get("type") == "_close":
				_forget(remote, "Connection closed")
			else:
				_receive_payload(remote if _serving else SERVER, bytes, _now)
			return
	if counter > _control_seen.get(remote, 0):
		var message := Wire.decode(_security.open(_bootstrap, "control", room, remote, target, frame))
		if not message.is_empty():
			_control_seen[remote] = counter
			_control(remote, message)
			return
	rejected_frames += 1


func _send_control(target: int, message: Dictionary) -> bool:
	var bytes := Wire.encode(message)
	if bytes.is_empty():
		return false
	_control_number += 1
	return _put(target, _security.seal(_bootstrap, "control", room, _socket_id, target, _control_number, bytes))


func _seek() -> void:
	_challenge = _security.random(16).hex_encode()
	_send_control(SERVER_ID, {"type": "seek", "key": _public_key, "nonce": _challenge})
	_seek_needed = true
	_seek_at = _now + 2000


func _announce() -> void:
	if _socket_id != SERVER_ID and not _status.is_empty() and accepting:
		_offer(SERVER_ID, "", "")


func _offer(remote: int, challenge: String, sealed: String) -> bool:
	var details := [_status.session, _status.epoch, _status.actions, _status.seat]
	return _send_control(remote, {"type": "authority", "status": _status, "proof": _proof,
		"nonce": challenge, "seed": sealed, "signature": _security.sign_proof(_identity, "authority",
			[room, _socket_id, remote, challenge, sealed, details])})


func _control(remote: int, message: Dictionary) -> void:
	match message.get("type"):
		"seek":
			if _serving and accepting and not _status.is_empty() and Wire.token(message.get("nonce")):
				_answer(remote, message)
		"authority":
			_verify_offer(remote, message)


func _answer(remote: int, message: Dictionary) -> void:
	var public_key := Security.public_identity(message.get("key"))
	var previous: Dictionary = _peers.get(remote, {})
	if public_key == null or previous.get("read", 0) > 0 or (previous.is_empty() and _peers.size() >= 5):
		return
	var seed := _security.random(32)
	var sealed := _security.encrypt_seed(public_key, seed)
	if sealed.is_empty() or not _offer(remote, message.nonce, sealed):
		return
	_peers[remote] = {"key": seed, "read": 0, "sent": 0, "public_key": message.key}
	if previous.is_empty():
		connected.emit(remote)


func _verify_offer(remote: int, message: Dictionary) -> void:
	var status: Variant = message.get("status")
	var nonce: Variant = message.get("nonce")
	var sealed: Variant = message.get("seed")
	if not status is Dictionary or status.get("kind") != "relay" or status.get("room") != room \
			or not Wire.token(status.get("session")) \
			or not Wire.integer(status.get("epoch"), _min_epoch, Wire.MAX_EPOCH) \
			or not Wire.integer(status.get("actions"), 0, Wire.MAX_EPOCH) \
			or not Wire.integer(status.get("seat"), 0, 3) \
			or (not _wanted_session.is_empty() and _wanted_session != status.session) \
			or not nonce is String or not sealed is String or sealed.length() > 344 \
			or (not nonce.is_empty() and (nonce != _challenge or _serving or _server_id != SERVER_ID)):
		return
	var key := _security.authority_key(message.get("proof"), _secret, room, status)
	if key != null and not _issuers_have_left(message.proof.chain):
		return
	var details := [status.session, status.epoch, status.actions, status.seat]
	var recipient := SERVER_ID if nonce.is_empty() else _socket_id
	if key == null or not _security.verify(key, "authority",
			[room, remote, recipient, nonce, sealed, details], message.get("signature")):
		rejected_frames += 1
		return
	if nonce.is_empty():
		if _serving:
			authority_seen.emit(status)
			if accepting and not _status.is_empty() and _newer(_status, status):
				_announce()
		elif _server_id == SERVER_ID and _challenge.is_empty():
			_seek_needed = true
			_seek_at = _now
		return
	var seed := _security.decrypt_seed(_identity, sealed)
	if seed.size() != 32:
		rejected_frames += 1
		return
	_seek_needed = false
	_server_id = remote
	_challenge = ""
	_peers[remote] = {"key": seed, "read": 0, "sent": 0}
	connected.emit(SERVER)


static func _newer(a: Dictionary, b: Dictionary) -> bool:
	if a.epoch != b.epoch:
		return a.epoch > b.epoch
	if a.actions != b.actions:
		return a.actions > b.actions
	return a.seat < b.seat
