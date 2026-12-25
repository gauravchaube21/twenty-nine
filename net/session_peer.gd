extends RefCounted

const Wire = preload("res://net/protocol.gd")
const Net = preload("res://net/net.gd")
const Local = preload("res://net/transport_local.gd")
const TCP = preload("res://net/transport_tcp.gd")
const Relay = preload("res://net/transport_relay.gd")

const CHECK_MS := 3000
const SUSPEND_MS := 5000


static func relay(link: Local) -> Relay:
	if link == null:
		return null
	return link if link is Relay else link.relay_context


static func endpoint(data: Dictionary, local: bool, room: String = "") -> bool:
	if not Wire.integer(data.get("seat"), 0, 3):
		return false
	if not room.is_empty():
		return data.get("kind") == "relay" and data.get("room") == room
	return data.get("kind", "lan") == "lan" and data.get("address") is String and (
		(data.address.is_empty() and data.get("port") == 0 and local)
		or (Net.private_ipv4(data.address) and Wire.integer(data.get("port"), 1, 65535) and not local))


static func status(data: Variant, session: String, local: bool, room: String = "") -> bool:
	return data is Dictionary and data.get("session") == session and endpoint(data, local, room) \
		and Wire.integer(data.get("epoch"), 1, Wire.MAX_EPOCH) \
		and Wire.integer(data.get("actions"), 0, 2147483647)


static func newer(a: Dictionary, b: Dictionary) -> bool:
	if a.epoch != b.epoch:
		return a.epoch > b.epoch
	if a.actions != b.actions:
		return a.actions > b.actions
	return a.seat < b.seat


static func address(link: Local, seat: int) -> Dictionary:
	var internet := relay(link)
	if internet != null:
		return {"seat": seat, "kind": "relay", "room": internet.room}
	return {"seat": seat, "kind": "lan", "address": link.address if link is TCP else "",
		"port": link.port if link is TCP else 0}


static func register(link: Local, bus: Dictionary, session: String, seat: int) -> void:
	link.recovery_bus = bus
	if not link is TCP and not link is Relay:
		if not bus.has(session):
			bus[session] = {}
		bus[session][seat] = weakref(link)


static func connect_link(target: Dictionary, bus: Dictionary, session: String) -> Local:
	if not target.address.is_empty():
		var tcp := TCP.new()
		return tcp if tcp.connect_to(target.address, target.port) == OK else null
	var seats: Dictionary = bus.get(session, {})
	var entry: WeakRef = seats.get(target.get("seat", -1))
	var listener: Local = entry.get_ref() if entry != null else null
	return listener.attach_local() if listener != null else null
