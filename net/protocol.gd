extends RefCounted

const Game = preload("res://core/game.gd")
const VERSION := 4
const MAX_BYTES := 32 * 1024
const MAX_QUEUE := 4 * MAX_BYTES
const HANDSHAKE_MS := 5000
const PING_MS := 2000
const SILENCE_MS := 10000
const MAX_RATE := 32
const MAX_EPOCH := 2147483647


static func encode(message: Dictionary) -> PackedByteArray:
	var bytes := JSON.stringify(message).to_utf8_buffer()
	return bytes if bytes.size() <= MAX_BYTES else PackedByteArray()


static func decode(bytes: PackedByteArray) -> Dictionary:
	if bytes.is_empty() or bytes.size() > MAX_BYTES:
		return {}
	var parser := JSON.new()
	if parser.parse(bytes.get_string_from_utf8()) != OK:
		return {}
	return _restore_integers(parser.data) if parser.data is Dictionary else {}


static func _restore_integers(value: Variant) -> Variant:
	# All protocol numbers are integers. Keep invalid fractions for schema checks.
	if value is float and value >= -2147483648.0 and value <= 2147483647.0 and floor(value) == value:
		return int(value)
	if value is Dictionary:
		for key: String in value:
			value[key] = _restore_integers(value[key])
	elif value is Array:
		for i in range(value.size()):
			value[i] = _restore_integers(value[i])
	return value


static func fields(data: Dictionary, keys: Array) -> bool:
	return data.size() == keys.size() and data.has_all(keys)


static func integer(value: Variant, low: int, high: int) -> bool:
	if value is int:
		return value >= low and value <= high
	return value is float and value >= low and value <= high and floor(value) == value


static func valid_name(value: Variant) -> bool:
	if not value is String or value.length() < 1 or value.length() > 32 \
			or value.strip_edges() != value:
		return false
	for i in range(value.length()):
		var point: int = value.unicode_at(i)
		if point < 32 or (point >= 127 and point <= 159) or point == 0xfffd:
			return false
	return true


static func token(value: Variant) -> bool:
	return value is String and value.length() == 32 and value.is_valid_hex_number(false)


static func rules(value: Variant) -> bool:
	if not value is Dictionary:
		return false
	var stake: Variant = value.get("single_points", Game.DEFAULT_SINGLE_POINTS)
	if not (stake is int or stake is float) or (stake != Game.LEGACY_SINGLE_POINTS and stake != Game.DEFAULT_SINGLE_POINTS):   # JSON reads numbers back as floats
		return false
	value = value.duplicate()
	value.erase("single_points")
	if not fields(value, Game.default_rules().keys()):
		return false
	for key: String in value:
		if not value[key] is bool:
			return false
	return true


static func settings(data: Dictionary) -> bool:
	return valid_name(data.get("name")) and integer(data.get("bot"), 0, 3) \
		and integer(data.get("seconds"), 5, 180) and rules(data.get("rules"))


static func action(value: Variant) -> bool:
	if not value is Dictionary or not value.get("type") is String:
		return false
	match value.type:
		"bid":
			return fields(value, ["type", "value"]) and integer(value.value, 16, 29)
		"play":
			return fields(value, ["type", "card"]) and value.card is String \
				and value.card.length() <= 3 and value.card in Game.deck()
		"trump":
			if value.get("mode") == "suit":
				return fields(value, ["type", "mode", "suit"]) and value.suit in Game.SUITS
			return fields(value, ["type", "mode"]) and value.mode in ["seventh", "joker", "reverse"]
		"pass", "double", "redouble", "skip", "single", "ask", "marriage":
			return fields(value, ["type"])
	return false


static func request(data: Dictionary) -> bool:
	if not data.get("type") is String:
		return false
	match data.type:
		"hello":
			if not integer(data.get("version"), 0, 65535):
				return false
			if data.has("token"):
				return token(data.token) and (fields(data, ["type", "version", "token"]) \
					or (fields(data, ["type", "version", "token", "session", "min_epoch"]) \
						and token(data.session) and integer(data.min_epoch, 1, MAX_EPOCH)))
			return fields(data, ["type", "version", "name", "seat"]) \
				and valid_name(data.name) and integer(data.seat, -1, 3)
		"seat":
			return fields(data, ["type", "seat"]) and integer(data.seat, 0, 3)
		"swap":
			return fields(data, ["type", "a", "b"]) and integer(data.a, 0, 3) \
				and integer(data.b, 0, 3)
		"configure":
			return fields(data, ["type", "name", "bot", "seconds", "rules"]) and settings(data)
		"act":
			return fields(data, ["type", "revision", "action"]) \
				and integer(data.revision, 0, 2147483647) and action(data.action)
		"handoff_ready":
			return fields(data, ["type", "offer", "port"]) \
				and integer(data.offer, 1, 2147483647) and integer(data.port, 0, 65535)
		"standby_ready":
			return fields(data, ["type", "port"]) and integer(data.port, 0, 65535)
		"session_query":
			return token(data.get("session")) and (fields(data, ["type", "session"]) \
				or (fields(data, ["type", "session", "authority"]) and data.authority is Dictionary))
		"start", "handoff", "leave", "pong":
			return fields(data, ["type"])
	return false
