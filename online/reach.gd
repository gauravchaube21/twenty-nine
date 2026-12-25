extends RefCounted
## Internet play, seen from the screens (WP K): is it offered, what an invitation looks like, how a typed or pasted text becomes a code, and
## what to tell the player when something goes wrong. Everything the screens need to know about net/ for the internet lives here, in one
## small wrapper, so that the rest of online/ never names a function that only exists once the relay work (P5) is merged:
##  - Net.relay_address() is looked up by name; until it exists the internet counts as "not available" (empty address).
##  - net/transport_relay.gd is loaded by path, only when the file exists.
## Debug only: `--net-standin` (with --net-test) shows the internet screens with the made-up address STANDIN. It is never contacted:
## Net.relay_address() is what the transports read, and the stand-in changes nothing there.

const Net = preload("res://net/net.gd")
const STANDIN := "wss://stand-in.invalid"        # a name that can never resolve (the reserved .invalid)
const RELAY_PATH := "res://net/transport_relay.gd"
const CODE_LENGTH := 16
const NEARBY_LENGTH := 10
const KEY_LENGTH := 24                            # the key that opens a table at the relay (joining needs none)

static var preview_standin := false               # set by the scripted screens check
static var force_offline := false                 # debug: pretend the phone has no network at all (screens check)


## The relay's address, "" when the app has none (browser, no relay deployed, relay work not merged yet).
static func address() -> String:
	var s: GDScript = Net
	if s.has_method("relay_address"):
		var a: Variant = s.call("relay_address")
		if a is String and a != "":
			return a
	if OS.is_debug_build() and (preview_standin or "--net-standin" in OS.get_cmdline_user_args()):
		return STANDIN
	return ""


## "Over the internet" is shown only when this is true.
static func available() -> bool:
	return address() != ""


## True when the relay transport can really be created (false for the stand-in, or while the relay work is not merged).
static func can_connect() -> bool:
	var s: GDScript = Net
	return s.has_method("relay_address") and String(s.call("relay_address")) != "" and ResourceLoader.exists(RELAY_PATH)


static func relay_script() -> GDScript:
	return load(RELAY_PATH) as GDScript if ResourceLoader.exists(RELAY_PATH) else null


# --- codes ---------------------------------------------------------------------------------------------------------

## 16 characters as four groups of four, for reading aloud ("ABCD EFGH JKLM NPQR").
static func grouped(code: String) -> String:
	var c := plain(code)
	if c.length() != CODE_LENGTH:
		return c
	return "%s %s %s %s" % [c.substr(0, 4), c.substr(4, 4), c.substr(8, 4), c.substr(12, 4)]


## Two lines, for the large display in the lobby ("ABCD EFGH" over "JKLM NPQR").
static func grouped_two_lines(code: String) -> String:
	var c := plain(code)
	if c.length() != CODE_LENGTH:
		return c
	return "%s %s\n%s %s" % [c.substr(0, 4), c.substr(4, 4), c.substr(8, 4), c.substr(12, 4)]


## Capital letters and digits only (no spaces, no dashes).
static func plain(text: String) -> String:
	var out := ""
	for ch in text.to_upper():
		if (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9"):
			out += ch
	return out


static func _valid_chars(code: String) -> bool:
	for ch in code:
		if Net.ALPHABET.find(ch) < 0:
			return false
	return true


## Finds an invitation in whatever the player typed or pasted: "abcd efgh jklm npqr", "ABCD-EFGH-JKLM-NPQR", or a whole message that
## contains one. Returns {kind: "internet"|"nearby"|"", code: canonical}. An internet code has 16 characters from the alphabet (no 0 O 1 I).
## A nearby code has 10 and counts only when it decodes to a private address and a port: ordinary words such as "strengthen" fit the
## alphabet and must not be taken for one.
static func parse(text: String) -> Dictionary:
	# runs of letters and digits, in order
	var runs: Array[String] = []
	var run := ""
	for ch in text.to_upper():
		if (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9"):
			run += ch
		else:
			if run != "":
				runs.append(run)
			run = ""
	if run != "":
		runs.append(run)
	var nearby := ""
	for i in range(runs.size()):
		var joined := ""
		for j in range(i, runs.size()):
			joined += runs[j]
			if joined.length() >= CODE_LENGTH:
				break
		if joined.length() == CODE_LENGTH and _valid_chars(joined):
			return {"kind": "internet", "code": joined}
	for i in range(runs.size()):
		var joined2 := ""
		for j in range(i, runs.size()):
			joined2 += runs[j]
			if joined2.length() >= NEARBY_LENGTH:
				break
		if nearby == "" and joined2.length() == NEARBY_LENGTH and _valid_chars(joined2) and not Net.decode_code(joined2).is_empty():
			nearby = joined2
	if nearby != "":
		return {"kind": "nearby", "code": nearby}
	return {"kind": "", "code": ""}


## The table key in what the player typed or pasted: 24 characters from the alphabet, "" when it is not one.
static func parse_key(text: String) -> String:
	var k := plain(text)
	return k if k.length() == KEY_LENGTH and _valid_chars(k) else ""


# --- the phone's connection and the messages ---------------------------------------------------------------------

## Does this phone have any network at all (Wi-Fi or mobile data)? Cellular interfaces are not listed by Net.local_networks(), which is
## made for nearby play; here every interface with an address counts, except loopback and link-local ones.
static func has_network() -> bool:
	if force_offline:
		return false
	for iface: Dictionary in IP.get_local_interfaces():
		var name := String(iface.get("name", "")).to_lower()
		if name == "lo" or name.begins_with("tun") or name.begins_with("tap"):
			continue
		for a: String in iface.get("addresses", []):
			if a.begins_with("127.") or a.begins_with("169.254.") or a == "::1" or a.to_lower().begins_with("fe80"):
				continue
			if a != "":
				return true
	return false


## What to tell the player. `reason` is the text the session layer gave (or ""), `relay_seen` is whether the relay's socket ever opened for
## this try, `joining` is true for someone joining (false for the owner opening a table).
## Which of these can really happen with the relay as built (checked against ~/twentynine-net, read only):
##  - Reasons that really come out of net/ for the internet: "Internet table is unavailable" (the guest gave up after 10 s without a table),
##    "Internet table expired" and "Room expired" (the room's 6 hours or 10 idle minutes), "Relay connection closed" / "timed out",
##    "Relay heartbeat timed out", "Relay handoff limit reached", "Protocol version mismatch ...", "Lobby is full".
##  - "Internet table is unavailable" is the one failure a joiner sees when nothing answers. The relay answers an
##    unknown room with HTTP 404 and a full room with 409 before any WebSocket exists, and Godot does not report the status, so a wrong code,
##    a closed table, a relay that is down and a used-up daily allowance all look the same: the socket never opens. relay_seen = true
##    (socket open, nobody answered) is the one case that tells "no table with this code, or it has closed".
##  - The daily allowance cannot be recognised by the client today; its message is used only if the reason says so (quota, limit, 429, 1015).
static func explain(reason: String, relay_seen := false, joining := true) -> String:
	var low := reason.to_lower()
	if low.begins_with("protocol version mismatch") or low.contains("version mismatch"):
		return "This table runs a different version of the game. Update the app on both phones."
	for key in ["quota", "limit exceeded", "daily limit", "429", "1015"]:
		if low.contains(key):
			return "The free internet service has reached today's limit. Playing over the internet works again tomorrow. Nearby play still works."
	if low.contains("expired") or low.contains("table closed"):
		return "This table has closed. Ask for a new code."
	if low.contains("full"):
		return "This table is full."
	if not has_network():
		return "No internet. Connect to Wi-Fi or switch on mobile data, then try again."
	if low.contains("unavailable") or low.contains("relay") or low.contains("heartbeat") or low == "":
		if joining and relay_seen:
			return "No table with this code, or the table has closed. Check the code and ask for a new one if needed."
		return "The relay is not reachable right now. Check the code and try again in a moment." if joining \
			else "No table could be opened: the relay is not reachable, or it does not accept your table key. Check the key and try again."
	if low.contains("seat") and low.contains("reserved"):
		return "That seat is taken."
	return reason


## A line for the screen while the link is being made or has been lost: "" when everything is fine.
static func status_line(connected: bool, reconnecting: bool) -> String:
	if reconnecting:
		return "Reconnecting to the table…"
	if not connected:
		return "Connecting through the relay…"
	return ""


## Share text and the code. Kept short; no name of the sender.
static func share_text(code: String) -> String:
	return "Play Twenty-Nine with me over the internet. Open the game, choose Play with friends, Join a table, Over the internet, and enter this code:\n%s" % grouped(code)


## Opens the Android share sheet with the text (through the AndroidRuntime singleton). Returns false when that is not possible, so the
## caller can fall back to copying. Not tested on a phone.
static func share(text: String, title := "Share the table code") -> bool:
	if OS.get_name() != "Android" or not Engine.has_singleton("AndroidRuntime"):
		return false
	var runtime: Object = Engine.get_singleton("AndroidRuntime")
	var activity: Object = runtime.call("getActivity")
	var intent_class: Object = JavaClassWrapper.wrap("android.content.Intent")
	if activity == null or intent_class == null:
		return false
	var intent: Object = intent_class.call("Intent")
	if intent == null:
		return false
	intent.call("setAction", "android.intent.action.SEND")
	intent.call("setType", "text/plain")
	intent.call("putExtra", "android.intent.extra.TEXT", text)
	var chooser: Object = intent_class.call("createChooser", intent, title)
	if chooser == null:
		return false
	activity.call("startActivity", chooser)
	return true
