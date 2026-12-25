extends RefCounted

const ALPHABET := "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
const NETWORK_ORDER := ["hotspot", "wifi", "ethernet"]


static func available() -> bool:
	return OS.get_name() == "Android" or (
		OS.is_debug_build() and "--net-test" in OS.get_cmdline_user_args())


static func local_networks() -> Array[Dictionary]:
	var networks: Array[Dictionary] = []
	for interface: Dictionary in IP.get_local_interfaces():
		var kind := _network_kind(interface.name)
		if kind.is_empty():
			continue
		for address: String in interface.addresses:
			if private_ipv4(address):
				networks.append({"name": interface.name, "address": address, "kind": kind})
	networks.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.kind != b.kind:
			return NETWORK_ORDER.find(a.kind) < NETWORK_ORDER.find(b.kind)
		return a.name < b.name if a.name != b.name else a.address < b.address)
	return networks


static func _network_kind(interface: String) -> String:
	var name := interface.to_lower()
	var sysfs := "/sys/class/net/" + interface
	# A positive list keeps cellular, VPN, virtual and tunnel interfaces out regardless of IP.
	if FileAccess.file_exists(sysfs + "/tun_flags"):
		return ""
	for prefix: String in ["ap", "swlan", "softap", "hotspot"]:
		if name.begins_with(prefix):
			return "hotspot"
	if OS.get_name() == "Android" and name == "wlan1":
		return "hotspot"
	for prefix: String in ["wlan", "wlp", "wlx", "wifi"]:
		if name.begins_with(prefix):
			return "wifi"
	for prefix: String in ["eth", "end", "enp", "eno", "ens", "enx"]:
		if name.begins_with(prefix):
			return "ethernet"
	if name.begins_with("en") and name.trim_prefix("en").is_valid_int():
		return "ethernet"
	# Linux can put the LAN address on a bridge instead of its physical port.
	var ports := DirAccess.open(sysfs + "/brif")
	if ports != null:
		for member: String in ports.get_directories():
			if DirAccess.dir_exists_absolute("/sys/class/net/" + member + "/device") \
					and not _network_kind(member).is_empty():
				return "ethernet"
	return ""


static func local_address(remote: String = "") -> String:
	var networks := local_networks()
	for network: Dictionary in networks:
		if same_subnet(network.address, remote):
			return network.address
	return networks[0].address if not networks.is_empty() else ""


static func is_local_address(address: String) -> bool:
	return local_networks().any(func(network: Dictionary) -> bool: return network.address == address)


static func same_subnet(address: String, other: String, prefix: int = 24) -> bool:
	if prefix < 8 or prefix > 30 or not private_ipv4(address) or not private_ipv4(other):
		return false
	var diff := 0
	var a := address.split(".")
	var b := other.split(".")
	for i in range(4):
		diff = (diff << 8) | (int(a[i]) ^ int(b[i]))
	return diff >> (32 - prefix) == 0


static func private_ipv4(address: String) -> bool:
	var parts := address.split(".")
	if parts.size() != 4:
		return false
	for part: String in parts:
		if part.length() > 3 or not part.is_valid_int() or str(int(part)) != part \
				or int(part) < 0 or int(part) > 255:
			return false
	var first := int(parts[0])
	var second := int(parts[1])
	return first == 10 or (first == 172 and second >= 16 and second <= 31) \
		or (first == 192 and second == 168)


static func join_code(address: String, port: int) -> String:
	if not private_ipv4(address) or port < 1 or port > 65535:
		return ""
	var bits := 0
	for part: String in address.split("."):
		bits = (bits << 8) | int(part)
	bits = (bits << 16) | port
	var code := ""
	for i in range(9, -1, -1):
		code += ALPHABET[(bits >> (i * 5)) & 31]
	return code


static func decode_code(code: String) -> Dictionary:
	if code.length() != 10:
		return {}
	var bits := 0
	for letter: String in code.to_upper():
		var digit := ALPHABET.find(letter)
		if digit < 0:
			return {}
		bits = (bits << 5) | digit
	if bits >> 48 != 0:
		return {}
	var address := "%d.%d.%d.%d" % [
		(bits >> 40) & 255, (bits >> 32) & 255, (bits >> 24) & 255, (bits >> 16) & 255,
	]
	var port := bits & 65535
	return {"address": address, "port": port} if private_ipv4(address) and port > 0 else {}


static func relay_address() -> String:
	if OS.get_name() == "Web":
		return ""
	var pattern := RegEx.new()
	var args := OS.get_cmdline_user_args()
	var override := args.find("--relay")
	if OS.is_debug_build() and override >= 0:
		pattern.compile("^ws://127\\.0\\.0\\.1:([1-9][0-9]{0,4})$")
		var wanted: String = args[override + 1] if override + 1 < args.size() else ""
		if wanted == "bundled":      # test runs against the owner's real relay
			return _bundled_address()
		var match_url := pattern.search(wanted)
		if match_url != null and int(match_url.get_string(1)) <= 65535:
			return match_url.get_string()
		return ""
	if OS.get_name() != "Android":
		return ""
	return _bundled_address()


static func _bundled_address() -> String:
	var pattern := RegEx.new()
	var address := ""
	if FileAccess.file_exists("res://relay/address.txt"):
		address = FileAccess.get_file_as_string("res://relay/address.txt").strip_edges()
	elif ResourceLoader.exists("res://net/relay_address.gd"):
		var bundled: Script = load("res://net/relay_address.gd")
		address = bundled.get_script_constant_map().get("ADDRESS", "")
	pattern.compile("^wss://[a-z0-9-]+\\.[a-z0-9-]+\\.workers\\.dev$")
	return address if not address.is_empty() and pattern.search(address) != null else ""


## The key that opens a table at the relay. The player enters it once; it is never part of the app. Joining does not need it.
static var table_key := ""


static func relay_key() -> String:
	var args := OS.get_cmdline_user_args()
	var at := args.find("--relay-key")
	if OS.is_debug_build() and at >= 0 and at + 1 < args.size():
		return args[at + 1]
	if OS.is_debug_build() and OS.has_environment("TWENTYNINE_TABLE_KEY"):
		return OS.get_environment("TWENTYNINE_TABLE_KEY")
	return table_key
