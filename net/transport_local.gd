extends RefCounted

signal connected(peer: int)
signal received(peer: int, message: Dictionary)
signal disconnected(peer: int, reason: String)
signal fault(peer: int, reason: String)

const Wire = preload("res://net/protocol.gd")
const SERVER := 1
const MAX_LINKS := 8
const MAX_PENDING := 64
const READ_BATCH := 16


class Pipe:
	var to_host: Array[PackedByteArray] = []
	var to_guest: Array[PackedByteArray] = []
	var guest_open := true
	var host_open := true
	var announced := false


var accepting := true
var recovery_bus: Dictionary = {}
var _links: Dictionary = {}
var _pipe: Pipe
var local_peer := -1
var owner_link := false
var relay_context: RefCounted
var _announced := false
var _next_peer := 2
var _rates: Dictionary = {}


func attach_local() -> RefCounted:
	if not accepting or _links.size() >= MAX_LINKS:
		return null
	var pipe := Pipe.new()
	var client: RefCounted = load("res://net/transport_local.gd").new()
	client.local_peer = _allocate_peer()
	client.recovery_bus = recovery_bus
	_links[client.local_peer] = pipe
	client._pipe = pipe
	return client


func send(peer: int, message: Dictionary) -> bool:
	return _send_payload(peer, Wire.encode(message))


func _send_payload(peer: int, bytes: PackedByteArray) -> bool:
	if bytes.is_empty() or bytes.size() > Wire.MAX_BYTES:
		return false
	var pipe: Pipe = _pipe if peer == SERVER else _links.get(peer)
	if pipe == null or not pipe.host_open or not pipe.guest_open:
		return false
	var queue := pipe.to_host if peer == SERVER else pipe.to_guest
	if queue.size() >= MAX_PENDING:
		drop(peer)
		return false
	queue.append(bytes)
	return true


func address_of(_peer: int) -> String:
	return ""


func stop_accepting() -> void:
	accepting = false


func drained() -> bool:
	return _links.is_empty() and _pipe == null


func drop(peer: int, flush: bool = false) -> void:
	if peer == SERVER and _pipe != null:
		_pipe.guest_open = false
		if not flush:
			_pipe.to_host.clear()
		_pipe = null
		_ended(peer, "Connection closed")
	elif _links.has(peer):
		var pipe: Pipe = _links[peer]
		pipe.host_open = false
		if not flush:
			pipe.to_guest.clear()
		_links.erase(peer)
		_ended(peer, "Connection closed")


func close() -> void:
	stop_accepting()
	for peer: int in _links.keys():
		drop(peer)
	drop(SERVER)


func poll(now: int) -> void:
	if _pipe != null:
		if not _announced:
			_announced = true
			connected.emit(SERVER)
		for _i in range(READ_BATCH):
			if _pipe == null or _pipe.to_guest.is_empty():
				break
			_receive_payload(SERVER, _pipe.to_guest.pop_front(), now)
		if _pipe != null and not _pipe.host_open and _pipe.to_guest.is_empty():
			drop(SERVER)
	for peer: int in _links.keys():
		if not _links.has(peer):
			continue
		var pipe: Pipe = _links[peer]
		if not pipe.announced:
			pipe.announced = true
			connected.emit(peer)
		for _i in range(READ_BATCH):
			if not pipe.host_open or pipe.to_host.is_empty():
				break
			_receive_payload(peer, pipe.to_host.pop_front(), now)
		if not pipe.guest_open and pipe.to_host.is_empty():
			drop(peer)


func _allocate_peer() -> int:
	var peer := _next_peer
	_next_peer += 1
	return peer


func _ended(peer: int, reason: String) -> void:
	_rates.erase(peer)
	disconnected.emit(peer, reason)


func _receive_payload(peer: int, bytes: PackedByteArray, now: int) -> void:
	# A server accepts only a small burst per connection. Clients receive host batches.
	if peer != SERVER:
		var rate: Array = _rates.get(peer, [now, 0])
		if now - int(rate[0]) >= 1000:
			rate = [now, 0]
		rate[1] += 1
		_rates[peer] = rate
		if rate[1] > Wire.MAX_RATE:
			fault.emit(peer, "Message rate exceeded")
			return
	var message := Wire.decode(bytes)
	if message.is_empty():
		fault.emit(peer, "Malformed JSON message")
	else:
		received.emit(peer, message)
