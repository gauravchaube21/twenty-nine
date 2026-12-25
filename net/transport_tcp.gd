extends "res://net/transport_local.gd"

const Net = preload("res://net/net.gd")
const HEADER := 4
const READ_BYTES := 16 * 1024


class Link:
	var stream: StreamPeerTCP
	var input: PackedByteArray
	var output: PackedByteArray
	var announced := false
	var closing := false
	var close_at := 0


var address := ""
var port := 0
var _listener := TCPServer.new()
var _sockets: Dictionary = {}
var _now := 0


func listen(bind_address: String, bind_port: int = 0) -> Error:
	if not Net.available():
		return ERR_UNAVAILABLE
	if not Net.is_local_address(bind_address) or bind_port < 0 or bind_port > 65535:
		return ERR_INVALID_PARAMETER
	if _listener.is_listening() or _sockets.has(SERVER):
		return ERR_ALREADY_IN_USE
	var result := _listener.listen(bind_port, bind_address)
	if result == OK:
		address = bind_address
		port = _listener.get_local_port()
		accepting = true
	return result


func connect_to(remote: String, remote_port: int, from_address: String = "") -> Error:
	if not Net.available():
		return ERR_UNAVAILABLE
	if not Net.private_ipv4(remote) or remote_port < 1 or remote_port > 65535:
		return ERR_INVALID_PARAMETER
	if _listener.is_listening() or _sockets.has(SERVER):
		return ERR_ALREADY_IN_USE
	var source := Net.local_address(remote) if from_address.is_empty() else from_address
	if source.is_empty() or (not from_address.is_empty() and not Net.is_local_address(source)):
		return ERR_UNCONFIGURED
	var stream := StreamPeerTCP.new()
	var result := stream.bind(0, source)
	if result == OK:
		result = stream.connect_to_host(remote, remote_port)
	if result == OK:
		address = source
		accepting = false
		_add(SERVER, stream)
	return result


func address_of(peer: int) -> String:
	var link: Link = _sockets.get(peer)
	return link.stream.get_connected_host() if link != null else ""


func _send_payload(peer: int, bytes: PackedByteArray) -> bool:
	var link: Link = _sockets.get(peer)
	if link == null:
		return super._send_payload(peer, bytes)
	if bytes.is_empty() or bytes.size() > Wire.MAX_BYTES:
		return false
	var frame := PackedByteArray()
	frame.resize(HEADER)
	frame.encode_u32(0, bytes.size())
	frame.append_array(bytes)
	return _queue(peer, frame)


func _queue(peer: int, frame: PackedByteArray) -> bool:
	var link: Link = _sockets.get(peer)
	if link == null or link.closing:
		return false
	if link.output.size() + frame.size() > Wire.MAX_QUEUE:
		drop(peer)
		return false
	link.output.append_array(frame)
	return true


func stop_accepting() -> void:
	super.stop_accepting()
	_listener.stop()


func drained() -> bool:
	return _sockets.is_empty() and super.drained()


func drop(peer: int, flush: bool = false) -> void:
	var link: Link = _sockets.get(peer)
	if link == null:
		super.drop(peer, flush)
	elif flush and not link.output.is_empty():
		link.closing = true
		link.close_at = _now + 1000
	else:
		link.stream.disconnect_from_host()
		_sockets.erase(peer)
		_ended(peer, "TCP connection closed")


func close() -> void:
	for peer: int in _sockets.keys():
		drop(peer)
	super.close()


func poll(now: int) -> void:
	_now = now
	super.poll(now)
	for _i in range(MAX_LINKS):
		if not _listener.is_connection_available():
			break
		var stream := _listener.take_connection()
		if stream == null:
			break
		if _sockets.size() >= MAX_LINKS or not Net.private_ipv4(stream.get_connected_host()):
			stream.disconnect_from_host()
		else:
			_add(_allocate_peer(), stream)
	for peer: int in _sockets.keys():
		if _sockets.has(peer):
			_poll_socket(peer)


func _add(peer: int, stream: StreamPeerTCP) -> void:
	var link := Link.new()
	link.stream = stream
	_sockets[peer] = link


func _poll_socket(peer: int) -> void:
	var link: Link = _sockets[peer]
	var stream := link.stream
	if stream.poll() != OK:
		drop(peer)
		return
	match stream.get_status():
		StreamPeerTCP.STATUS_CONNECTING:
			return
		StreamPeerTCP.STATUS_CONNECTED:
			if not link.announced:
				link.announced = true
				stream.set_no_delay(true)
				connected.emit(peer)
		_:
			drop(peer)
			return
	if not _sockets.has(peer):
		return
	if not link.output.is_empty():
		var result := stream.put_partial_data(link.output)
		if result[0] != OK:
			drop(peer)
			return
		link.output = link.output.slice(int(result[1]))
	if link.closing:
		if link.output.is_empty() or _now >= link.close_at:
			drop(peer)
		return
	var count := mini(stream.get_available_bytes(), READ_BYTES)
	if count > 0:
		var result := stream.get_partial_data(count)
		if result[0] != OK:
			drop(peer)
			return
		link.input.append_array(result[1])
	for _i in range(READ_BATCH):
		if link.input.size() < HEADER or not _sockets.has(peer) or link.closing:
			break
		var length := link.input.decode_u32(0)
		if length < 1 or length > Wire.MAX_BYTES:
			fault.emit(peer, "Invalid TCP frame length")
			break
		if link.input.size() < HEADER + length:
			break
		var payload := link.input.slice(HEADER, HEADER + length)
		link.input = link.input.slice(HEADER + length)
		_receive_payload(peer, payload, _now)
	if link.input.size() > Wire.MAX_QUEUE and _sockets.has(peer) and not link.closing:
		fault.emit(peer, "TCP receive queue exceeded")
