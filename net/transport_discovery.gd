extends RefCounted

signal found(name: String, address: String, port: int)
signal lobby_found(lobby: Dictionary)
signal lost(address: String, port: int)

const Net = preload("res://net/net.gd")
const Wire = preload("res://net/protocol.gd")
const TCP = preload("res://net/transport_tcp.gd")
const DISCOVERY_PORT := 29290
const INTERVAL_MS := 1000
const SWEEP_MS := 5000
const PROBE_MS := 500
const MAX_PROBES := 32
const MAX_DATAGRAM := 256
const EXPIRE_MS := 7000
const LIMITED_BROADCAST := "255.255.255.255"

var lobbies: Dictionary = {}
var _seen: Dictionary = {}
var _sender := PacketPeerUDP.new()
var _scanner := PacketPeerUDP.new()
var _listener: TCP
var _broadcast := ""
var _source := ""
var _prefix := 24
var _next := 0
var _next_sweep := 0
var _next_octet := 255
var _scan_tcp := true
var _probes: Dictionary = {}
var _pending: Dictionary = {}
var _lobby: Dictionary = {}
var _now := 0


static func subnet_broadcast(address: String) -> String:
	if not Net.private_ipv4(address):
		return ""
	return address.get_basename() + ".255"


func announce(address: String, broadcast: String) -> Error:
	if not Net.available():
		return ERR_UNAVAILABLE
	if not Net.is_local_address(address) or not Net.private_ipv4(broadcast):
		return ERR_INVALID_PARAMETER
	_sender.close()
	var result := _sender.bind(0, address)
	if result == OK:
		_sender.set_broadcast_enabled(true)
		_broadcast = broadcast
	else:
		_broadcast = ""
	_next = 0
	if _listener != null:
		_listener.close()
	_listener = TCP.new()
	if _listener.listen(address, DISCOVERY_PORT) == OK:
		_listener.connected.connect(_on_connected)
		_listener.received.connect(_on_query)
		_listener.disconnected.connect(_on_disconnected)
	else:
		_listener = null
	return OK if _listener != null else result


func scan(broadcast: String, address: String = "", prefix: int = 24, probe_tcp: bool = true) -> Error:
	if not Net.available():
		return ERR_UNAVAILABLE
	if not Net.private_ipv4(broadcast) or prefix < 8 or prefix > 30:
		return ERR_INVALID_PARAMETER
	if address.is_empty():
		for network: Dictionary in Net.local_networks():
			if Net.same_subnet(network.address, broadcast, prefix):
				address = network.address
				break
	if not Net.is_local_address(address) or not Net.same_subnet(address, broadcast, prefix):
		return ERR_INVALID_PARAMETER
	_close_scan()
	_source = address
	_prefix = prefix
	_scan_tcp = probe_tcp
	# Binding a broadcast destination is platform specific and misses limited broadcasts.
	# Accept IPv4 datagrams on all interfaces, then filter the actual sender's subnet.
	var result := _scanner.bind(DISCOVERY_PORT, "0.0.0.0")
	return OK if probe_tcp else result


func poll(now: int, lobby_name: String = "", lobby_port: int = 0, people: int = 0, open_seats: int = 4) -> void:
	_now = now
	if Wire.valid_name(lobby_name) and Wire.integer(lobby_port, 1, 65535):
		_lobby = {"type": "lobby", "name": lobby_name, "people": people,
			"open_seats": open_seats, "port": lobby_port}
		_announce_udp(now)
		if _listener != null:
			_listener.poll(now)
			for peer: int in _pending.keys():
				if now >= _pending[peer]:
					_listener.drop(peer)
	if _source.is_empty():
		return
	_receive_udp()
	if _scan_tcp:
		_sweep(now)
	for key: String in _seen.keys():
		if now - _seen[key] >= EXPIRE_MS:
			var lobby: Dictionary = lobbies[key]
			_seen.erase(key)
			lobbies.erase(key)
			lost.emit(lobby.address, lobby.port)


func _announce_udp(now: int) -> void:
	if _broadcast.is_empty() or now < _next:
		return
	_next = now + INTERVAL_MS
	var packet := Wire.encode({"name": _lobby.name, "port": _lobby.port})
	for destination: String in [_broadcast, LIMITED_BROADCAST]:
		if _sender.set_dest_address(destination, DISCOVERY_PORT) == OK:
			_sender.put_packet(packet)


func _receive_udp() -> void:
	for _i in range(32):
		if not _scanner.is_bound() or _scanner.get_available_packet_count() == 0:
			break
		var bytes := _scanner.get_packet()
		var source := _scanner.get_packet_ip()
		if bytes.size() > MAX_DATAGRAM or not Net.same_subnet(_source, source, _prefix):
			continue
		var beacon := Wire.decode(bytes)
		# Older beacons carried only the name and TCP port.
		if Wire.fields(beacon, ["name", "port"]):
			beacon.merge({"type": "lobby", "people": -1, "open_seats": -1})
		_record(source, beacon, true)


func _on_connected(peer: int) -> void:
	_pending[peer] = _now + PROBE_MS


func _on_disconnected(peer: int, _reason: String) -> void:
	_pending.erase(peer)


func _on_query(peer: int, data: Dictionary) -> void:
	if data == {"type": "who"} and not _lobby.is_empty():
		_listener.send(peer, _lobby)
	_listener.drop(peer, true)


func _sweep(now: int) -> void:
	for source: String in _probes.keys():
		var entry: Array = _probes[source]
		var link: TCP = entry[0]
		link.poll(now)
		if entry[2] or now >= entry[1] or link.drained():
			link.close()
			_probes.erase(source)
	if _next_octet >= 255 and now >= _next_sweep:
		_next_octet = 1
		_next_sweep = now + SWEEP_MS
	# Limit attempts per poll as well as sockets in flight.
	for _i in range(MAX_PROBES - _probes.size()):
		if _next_octet >= 255:
			break
		var remote := "%s.%d" % [_source.get_basename(), _next_octet]
		_next_octet += 1
		var link := TCP.new()
		if link.connect_to(remote, DISCOVERY_PORT, _source) != OK:
			continue
		var entry := [link, now + PROBE_MS, false]
		_probes[remote] = entry
		link.connected.connect(_query.bind(remote))
		link.received.connect(_answer.bind(remote))


func _query(peer: int, remote: String) -> void:
	_probes[remote][0].send(peer, {"type": "who"})


func _answer(_peer: int, data: Dictionary, remote: String) -> void:
	_probes[remote][2] = true
	_record(remote, data)


func _record(source: String, data: Dictionary, udp: bool = false) -> void:
	var minimum := -1 if udp else 0
	if not Wire.fields(data, ["type", "name", "people", "open_seats", "port"]) or data.type != "lobby" \
			or not Wire.valid_name(data.name) or not Wire.integer(data.people, minimum, 4) \
			or not Wire.integer(data.open_seats, minimum, 4) or not Wire.integer(data.port, 1, 65535):
		return
	var key := "%s:%d" % [source, int(data.port)]
	var first := not lobbies.has(key)
	var lobby := {"name": data.name, "address": source, "port": int(data.port),
		"people": int(data.people), "open_seats": int(data.open_seats)}
	if not first and lobby.people < 0:
		lobby.people = lobbies[key].people
		lobby.open_seats = lobbies[key].open_seats
	_seen[key] = _now
	if first or lobby != lobbies[key]:
		lobbies[key] = lobby
		if first:
			found.emit(lobby.name, source, lobby.port)
		lobby_found.emit(lobby.duplicate())


func _close_scan() -> void:
	_scanner.close()
	for entry: Array in _probes.values():
		entry[0].close()
	_probes.clear()
	lobbies.clear()
	_seen.clear()
	_source = ""
	_next_sweep = 0
	_next_octet = 255


func close() -> void:
	_sender.close()
	_broadcast = ""
	if _listener != null:
		_listener.close()
		_listener = null
	_pending.clear()
	_close_scan()
