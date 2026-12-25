extends RefCounted

const Net = preload("res://net/net.gd")
const Wire = preload("res://net/protocol.gd")
const DOMAIN := "TwentyNine/relay/v1/"
const MAX_CHAIN := 24
const OVERHEAD := 56

var _crypto := Crypto.new()


func mac(key: PackedByteArray, data: PackedByteArray) -> PackedByteArray:
	return _crypto.hmac_digest(HashingContext.HASH_SHA256, key, data)


func random(size: int) -> PackedByteArray:
	return _crypto.generate_random_bytes(size)


func identity() -> CryptoKey:
	return _crypto.generate_rsa(2048)


static func _digest(bytes: PackedByteArray) -> PackedByteArray:
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(bytes)
	return hash.finish()


static func invitation(public_key: String, salt: String) -> PackedByteArray:
	return _digest((DOMAIN + "invite\n" + salt + "\n" + public_key).to_utf8_buffer()).slice(0, 10)


static func show_code(secret: PackedByteArray) -> String:
	var code := ""
	for i in range(16):
		var bit := i * 5
		var cell := bit >> 3
		var word := (secret[cell] << 8) | (secret[cell + 1] if cell < 9 else 0)
		if i > 0 and i % 4 == 0:
			code += "-"
		code += Net.ALPHABET[(word >> (11 - (bit & 7))) & 31]
	return code


static func read_code(value: String) -> PackedByteArray:
	var code := value.strip_edges().to_upper()
	if code.length() == 19 and code[4] == "-" and code[9] == "-" and code[14] == "-":
		code = code.replace("-", "")
	if code.length() != 16:
		return PackedByteArray()
	var secret := PackedByteArray()
	secret.resize(10)
	for i in range(16):
		var digit := Net.ALPHABET.find(code[i])
		if digit < 0:
			return PackedByteArray()
		var bit := i * 5
		var cell := bit >> 3
		var word := digit << (11 - (bit & 7))
		secret[cell] |= word >> 8
		if cell < 9:
			secret[cell + 1] |= word & 255
	return secret


func room(secret: PackedByteArray) -> String:
	return mac(secret, (DOMAIN + "room").to_utf8_buffer()).slice(0, 16).hex_encode()


func bootstrap(secret: PackedByteArray) -> PackedByteArray:
	return mac(secret, (DOMAIN + "bootstrap").to_utf8_buffer())


static func _context(lane: String, room_id: String, sender: int, target: int) -> PackedByteArray:
	return (DOMAIN + "%s/%s/%d/%d/" % [lane, room_id, sender, target]).to_utf8_buffer()


func seal(key: PackedByteArray, lane: String, room_id: String, sender: int, target: int,
		counter: int, payload: PackedByteArray) -> PackedByteArray:
	var context := _context(lane, room_id, sender, target)
	var bytes := payload.duplicate()
	var pad := 16 - bytes.size() % 16
	for i in range(pad):
		bytes.append(pad)
	var iv := random(16)
	var cipher := AESContext.new()
	if cipher.start(AESContext.MODE_CBC_ENCRYPT, mac(key, context + PackedByteArray([1])), iv) != OK:
		return PackedByteArray()
	var frame := PackedByteArray()
	frame.resize(8)
	frame.encode_u64(0, counter)
	frame.append_array(iv)
	frame.append_array(cipher.update(bytes))
	cipher.finish()
	return frame + mac(mac(key, context + PackedByteArray([2])), context + frame)


func open(key: PackedByteArray, lane: String, room_id: String, sender: int, target: int,
		frame: PackedByteArray) -> PackedByteArray:
	if frame.size() < OVERHEAD + 16 or (frame.size() - OVERHEAD) % 16 != 0:
		return PackedByteArray()
	var context := _context(lane, room_id, sender, target)
	var body := frame.slice(0, -32)
	var tag := mac(mac(key, context + PackedByteArray([2])), context + body)
	if not _crypto.constant_time_compare(tag, frame.slice(-32)):
		return PackedByteArray()
	var cipher := AESContext.new()
	if cipher.start(AESContext.MODE_CBC_DECRYPT, mac(key, context + PackedByteArray([1])), body.slice(8, 24)) != OK:
		return PackedByteArray()
	var bytes := cipher.update(body.slice(24))
	cipher.finish()
	var pad := int(bytes[-1])
	if pad < 1 or pad > 16:
		return PackedByteArray()
	for i in range(pad):
		if bytes[bytes.size() - 1 - i] != pad:
			return PackedByteArray()
	return bytes.slice(0, bytes.size() - pad)


static func public_identity(pem: Variant) -> CryptoKey:
	if not pem is String or pem.length() < 400 or pem.length() > 460:
		return null
	var key := CryptoKey.new()
	if key.load_from_string(pem, true) != OK or not key.is_public_only():
		return null
	return key


func sign_proof(key: CryptoKey, label: String, values: Array) -> String:
	var digest := _digest((DOMAIN + label + JSON.stringify(values)).to_utf8_buffer())
	return Marshalls.raw_to_base64(_crypto.sign(HashingContext.HASH_SHA256, digest, key))


func verify(key: CryptoKey, label: String, values: Array, signature: Variant) -> bool:
	if not signature is String or signature.length() != 344:
		return false
	var digest := _digest((DOMAIN + label + JSON.stringify(values)).to_utf8_buffer())
	return _crypto.verify(HashingContext.HASH_SHA256, digest, Marshalls.base64_to_raw(signature), key)


func encrypt_seed(key: CryptoKey, seed: PackedByteArray) -> String:
	return Marshalls.raw_to_base64(_crypto.encrypt(key, seed))


func decrypt_seed(key: CryptoKey, sealed: String) -> PackedByteArray:
	if sealed.length() != 344:
		return PackedByteArray()
	return _crypto.decrypt(key, Marshalls.base64_to_raw(sealed))


func delegation(key: CryptoKey, room_id: String, session: String, public_key: String,
		epoch: int, seat: int, issuer: int) -> Array:
	var id := str(issuer)
	return [public_key, epoch, seat, id,
		sign_proof(key, "successor", [room_id, session, public_key, epoch, seat, id])]


func authority_key(proof: Variant, secret: PackedByteArray, room_id: String,
		status: Dictionary) -> CryptoKey:
	if not proof is Dictionary or not proof.get("salt") is String or not Wire.token(proof.salt) \
			or not proof.get("root") is String or proof.root.length() > 460 \
			or not proof.get("chain") is Array or proof.chain.size() > MAX_CHAIN \
			or not _crypto.constant_time_compare(invitation(proof.root, proof.salt), secret):
		return null
	var key := public_identity(proof.root)
	var previous := 1
	for grant: Variant in proof.chain:
		if key == null or not grant is Array or grant.size() != 5 \
				or not Wire.integer(grant[1], previous + 1, status.epoch) \
				or not Wire.integer(grant[2], 0, 3) \
				or not grant[3] is String or not grant[3].is_valid_int() \
				or int(grant[3]) < 2147483648 or int(grant[3]) > 4294967295 \
				or not verify(key, "successor", [room_id, status.session, grant[0], grant[1], grant[2], grant[3]], grant[4]):
			return null
		key = public_identity(grant[0])
		previous = grant[1]
	return key
