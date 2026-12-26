extends Node
## Playing with friends on this phone (P2): opens or joins a table on the local network, finds tables nearby, keeps the lobby and the
## session alive, hands the table over when the owner leaves and brings a lost connection back. Nothing here leaves the local network:
## the transports in net/ accept private addresses only.

const CONFIRM_MS := 9000              # how long the relay may take to open a table
const Net = preload("res://net/net.gd")
const Wire = preload("res://net/protocol.gd")
const Host = preload("res://net/session_host.gd")
const Guest = preload("res://net/session_guest.gd")
const TCP = preload("res://net/transport_tcp.gd")
const Discovery = preload("res://net/transport_discovery.gd")
const NetTable = preload("res://online/net_table.gd")
const Support = preload("res://online/android_support.gd")
const Reach = preload("res://online/reach.gd")

signal changed                       # the lobby, the people or the list of tables changed
signal started(table)                # the match began (or we joined a running one): the adapter for the table
signal ended(message: String)        # the table is gone or could not be reached
signal notice(text: String)          # a short message for the lobby or the table
signal table_changed                 # the owner of the table changed

const RESUME_FILE := "user://online_return.json"

var my_name := "Player"
var state := "idle"                  # idle | connecting | lobby | table | waiting
var host: Host
var guest: Guest
var table: NetTable
var is_owner := false
var code := ""
var found: Dictionary = {}           # "address:port" -> {name, address, port, seen}
var network: Dictionary = {}         # {address, broadcast} of this phone, empty without Wi-Fi
var support := Support.new()
var kind := "nearby"                 # nearby | internet (through the relay)
var relay_seen := false              # the relay's socket opened at least once for this try (tells "no such table" from "relay down")
var searching := false
var seat_wish := -1
var expected_humans := 0             # play again: start by itself when this many are back
var follow_name := ""                # play again as a guest: join the table with this name when it appears
var settings_kept: Dictionary = {}   # lobby settings of the last table (for play again)
var _scanner: Discovery
var _retired: Array = []
var _endpoint := {}
var _handing := false
var _scan_error := ""
var _reconnect_at := 0
var _reconnect_tries := 0
var _lost_at := 0
var _was_paused := false
var _return_plan: Array = []
var _saved_text := ""
var _save_at := 0
var _last_notice := ""
var _last_notice_at := 0
var _was_joined := false
var _lost_internet := false
var _opening := {}                   # the table being opened over the internet (key made on a worker thread): {relay, err, task}
var _confirm := {}                   # the table has its key and waits for the relay to open the room: {relay, until}
var _stale_tasks: Array = []         # key tasks of tables that were given up before they were ready: reaped when done


# --- the network of this phone -------------------------------------------------------------------

static var force_no_wifi := false        # debug: pretend there is no network (the scripted screens check)

static func local_network() -> Dictionary:
	if force_no_wifi:
		return {}
	var list: Array = Net.local_networks()          # hotspot, wifi, ethernet; never cellular or a tunnel
	if list.is_empty():
		return {}
	var pick: Dictionary = list[0]
	var args := OS.get_cmdline_user_args()
	var i := args.find("--net-address")             # debug: one of the listed networks
	if i >= 0 and i + 1 < args.size():
		for n: Dictionary in list:
			if n.address == args[i + 1]:
				pick = n
	return {"address": pick.address, "broadcast": Discovery.subnet_broadcast(pick.address), "kind": pick.kind, "name": pick.name}


static func friendly(reason: String) -> String:
	if reason.begins_with("Protocol version mismatch"):
		return "This table runs a different version of the game. Update the app on both phones."
	match reason:
		"Lobby is full":
			return "This table is full."
		"Seat is reserved":
			return "That seat is taken."
		"Match has ended":
			return "That match has just ended."
		"Host is opening the lobby":
			return "The table is still opening. Try again in a moment."
		"Return token is unknown":
			return "The table no longer knows you."
		"Seat is still connected":
			return "You are still connected to this table."
		"Connection timed out", "Host timed out", "Handshake timed out", "Connection closed", "TCP receive queue exceeded":
			return "Could not reach the table. Are you on the same Wi-Fi?"
		"Turn has changed or expired":
			return "Too late: that move was not accepted."
		"At least two connected players are required":
			return "At least two people are needed to start."
		"Hand off or close the session before leaving":
			return "Hand the table over first."
	return reason


func _ready() -> void:
	name = "OnlinePlay"
	network = local_network()
	set_process(true)


# --- opening a table ----------------------------------------------------------------------------------

## Returns "" or a message for the player.
## The rules a new table starts with: the engine's switches and the stake of the single hand (6 game points unless the owner picks 3).
static func _default_rules() -> Dictionary:
	var rules := TwentyNine.default_rules()
	rules["single_points"] = TwentyNine.DEFAULT_SINGLE_POINTS
	return rules


func open_table(level := 1, seconds := 45, rules := {}) -> String:
	shutdown(false)
	network = local_network()
	if network.is_empty():
		return "No Wi-Fi. Connect to a Wi-Fi network, or switch on the hotspot of one phone, and try again."
	var tcp := TCP.new()
	if tcp.listen(network.address) != OK or tcp.port == 0:
		return "Could not open a table on this network."
	host = Host.new(tcp)
	guest = _new_guest()
	var link: Object = host.owner_link()
	if link == null:
		return "Could not open a table."
	kind = "nearby"
	is_owner = true
	state = "connecting"
	code = Net.join_code(network.address, tcp.port)
	_endpoint = {"address": network.address, "port": tcp.port}
	settings_kept = {"name": _table_name(), "bot": level, "seconds": seconds, "rules": rules if not rules.is_empty() else _default_rules()}
	guest.join(link, my_name, seat_wish)
	var err := host.advertise(network.broadcast)
	if err != OK:
		push_warning("Table is not announced on the network (error %d); the code still works." % err)
	support.hold_multicast(true)
	support.keep_screen_on(true)
	return ""


## Opens a table over the internet (the relay). The phone needs a network, not Wi-Fi: mobile data is the normal case.
## Making the signing key of the table (RSA) can take a moment on a phone, so it runs on a worker thread; the lobby page says
## "Opening the table…" meanwhile and `changed` fires when it is ready (`ended` with a message when it failed).
## Returns "" or a message for the player.
func open_internet(level := 1, seconds := 45, rules := {}) -> String:
	shutdown(false)
	if not Reach.available():
		return "Playing over the internet is not available in this app."
	if not Reach.can_connect():
		return "Playing over the internet is not ready in this version."
	if not Reach.has_network():
		return Reach.explain("", false, false)
	var relay: RefCounted = Reach.relay_script().new()
	var job := {"relay": relay, "err": ERR_BUSY, "task": -1}
	job["task"] = WorkerThreadPool.add_task(func(): job["err"] = relay.call("listen"))
	_opening = job
	kind = "internet"
	relay_seen = false
	is_owner = true
	state = "connecting"
	code = ""
	_endpoint = {}
	settings_kept = {"name": _table_name(), "bot": level, "seconds": seconds, "rules": rules if not rules.is_empty() else _default_rules()}
	support.keep_screen_on(true)
	return ""


func _finish_open_internet() -> void:
	var job := _opening
	_opening = {}
	WorkerThreadPool.wait_for_task_completion(int(job.task))
	var relay: RefCounted = job.relay
	if job.err != OK:
		shutdown(false)
		ended.emit("Could not open a table over the internet.")
		return
	_confirm = {"relay": relay, "until": Time.get_ticks_msec() + CONFIRM_MS}


## The code is worth nothing until the relay has really opened the room (it refuses a wrong table key, and it may be out of reach): the lobby
## appears only then.
func _confirm_internet(now: int) -> void:
	var relay: RefCounted = _confirm.relay
	relay.call("poll", now)
	if not relay.call("online"):
		if now >= int(_confirm.until):
			shutdown(false)
			ended.emit(Reach.explain("", false, false))
		return
	_confirm = {}
	host = Host.new(relay)
	guest = _new_guest()
	var link: Object = host.owner_link()
	if link == null:
		shutdown(false)
		ended.emit("Could not open a table.")
		return
	code = Reach.plain(String(relay.get("invitation")))
	guest.join(link, my_name, seat_wish)
	changed.emit()


## Joins a table over the internet with its 16 character invitation (already cleaned by Reach.parse).
func join_internet(clean: String, wish := -1) -> String:
	shutdown(false)
	if not Reach.available():
		return "Playing over the internet is not available in this app."
	if not Reach.can_connect():
		return "Playing over the internet is not ready in this version."
	if not Reach.has_network():
		return Reach.explain("", false, true)
	guest = _new_guest()
	kind = "internet"
	relay_seen = false
	is_owner = false
	state = "connecting"
	code = clean
	_endpoint = {}
	seat_wish = wish
	var err := guest.connect_code(clean, my_name, wish)
	if err != OK:
		state = "idle"
		guest = null
		return "That code does not look right. Internet codes have 16 letters and numbers."
	support.keep_screen_on(true)
	return ""


func _table_name() -> String:
	var n := my_name.left(18)
	return ("%s's table" % n) if Wire.valid_name("%s's table" % n) else "Twenty-Nine"


## Joins by the 10 character code (typed, or made from a table that was found).
func join_code(text: String, wish := -1) -> String:
	shutdown(false)
	network = local_network()
	if network.is_empty():
		return "No Wi-Fi. Connect to the same Wi-Fi as your friends, or to the hotspot of one of their phones."
	var clean := text.strip_edges().replace(" ", "").replace("-", "").to_upper()
	var endpoint := Net.decode_code(clean)
	if endpoint.is_empty():
		return "That code does not look right. It has 10 letters and numbers."
	guest = _new_guest()
	kind = "nearby"
	is_owner = false
	state = "connecting"
	code = clean
	_endpoint = endpoint
	seat_wish = wish
	var err := guest.connect_code(clean, my_name, wish)
	if err != OK:
		state = "idle"
		guest = null
		return "Could not reach that table."
	support.hold_multicast(true)
	support.keep_screen_on(true)
	return ""


func _new_guest() -> Guest:
	var g := Guest.new()
	g.lobby_changed.connect(_on_lobby)
	g.peer_changed.connect(func(_p: Array): changed.emit())
	g.error.connect(_on_error)
	g.handoff_offered.connect(_on_handoff_offered)
	g.promoted.connect(_on_promoted)
	g.redirected.connect(_on_redirected)
	if g.has_signal("host_changed"):
		g.connect("host_changed", _on_host_changed)
	if g.has_signal("redirected_endpoint"):         # the relay work (P5): the table moved to another phone over the internet
		g.connect("redirected_endpoint", _on_redirected_endpoint)
	return g


# --- searching ----------------------------------------------------------------------------------------

func start_search() -> String:
	stop_search()
	network = local_network()
	if network.is_empty():
		return "No Wi-Fi."
	_scanner = Discovery.new()
	var err := _scanner.scan(network.broadcast, network.address, 24)
	if err != OK:
		_scanner = null
		_scan_error = "This network does not show nearby tables. Use a code."
		return _scan_error
	_scanner.lobby_found.connect(_on_lobby_found)
	_scanner.lost.connect(_on_lost)
	searching = true
	support.hold_multicast(true)
	return ""


func stop_search() -> void:
	if _scanner != null:
		_scanner.close()
		_scanner = null
	searching = false
	found.clear()
	if guest == null and host == null:
		support.hold_multicast(false)


func _on_lobby_found(lobby: Dictionary) -> void:
	var key := "%s:%d" % [lobby.address, int(lobby.port)]
	found[key] = lobby.duplicate()
	changed.emit()
	if state == "waiting" and String(lobby.name) == follow_name:
		_follow_join.call_deferred(String(lobby.address), int(lobby.port), seat_wish)   # never close the scanner from inside its own signal


func _on_lost(address: String, port: int) -> void:
	if found.erase("%s:%d" % [address, port]):
		changed.emit()


func _follow_join(address: String, port: int, wish: int) -> void:
	if state != "waiting":
		return
	var msg := join_code(Net.join_code(address, port), wish)
	if msg != "":
		ended.emit(msg)


# --- the loop -------------------------------------------------------------------------------------------

func _process(_dt: float) -> void:
	var now := Time.get_ticks_msec()
	if host != null:
		host.poll(now)
	if guest != null:
		guest.poll(now)
	for old: Host in _retired.duplicate():
		old.poll(now)
		if old.transport.drained():
			_retired.erase(old)
	if _scanner != null:
		_scanner.poll(now)
	if not _opening.is_empty() and WorkerThreadPool.is_task_completed(int(_opening.task)):
		_finish_open_internet()
	if not _confirm.is_empty():
		_confirm_internet(now)
	for tid: int in _stale_tasks.duplicate():
		if WorkerThreadPool.is_task_completed(tid):
			WorkerThreadPool.wait_for_task_completion(tid)
			_stale_tasks.erase(tid)
	if kind == "internet" and guest != null:
		if not relay_seen and guest.transport != null and guest.transport.has_method("online") and guest.transport.online():
			relay_seen = true
		if state in ["lobby", "table"]:
			if _was_joined and not guest.joined:
				_notice(Reach.status_line(true, true))
			elif not _was_joined and guest.joined and _lost_internet:
				_lost_internet = false
				_notice("Back at the table")
			if _was_joined and not guest.joined:
				_lost_internet = true
		_was_joined = guest.joined
	if state in ["lobby", "table"] and now >= _save_at:
		_save_at = now + 2000
		_save_return()
	if _reconnect_at > 0 and now >= _reconnect_at and (guest == null or not guest.joined):
		_try_reconnect(now)
	if expected_humans > 0 and is_owner and state == "lobby" and guest != null and guest.joined:
		if humans() >= expected_humans:
			expected_humans = 0
			guest.start()


func humans() -> int:
	var n := 0
	for p: Dictionary in guest.lobby.get("players", []) if guest != null else []:
		n += int(p.get("status") == "human")
	return n


func my_seat() -> int:
	return int(guest.view.get("seat", 0)) if guest != null and not guest.view.is_empty() else 0


# --- the lobby ------------------------------------------------------------------------------------------

func _on_lobby(lobby: Dictionary) -> void:
	_reconnect_at = 0
	_reconnect_tries = 0
	if is_owner and state == "connecting":
		# the table's settings, as the owner left them last time
		guest.configure(String(settings_kept.name), int(settings_kept.bot), int(settings_kept.seconds), settings_kept.rules)
	if not lobby.get("open", true):
		if state != "table":
			state = "table"
			_save_return()
			support.hold_multicast(false)          # the table is full of people already: nothing to search for
			table = NetTable.new(guest)
			started.emit(table)
		return
	if state in ["connecting", "waiting", "lobby"]:
		state = "lobby"
		_save_return()
	if is_owner:
		settings_kept = {"name": lobby.name, "bot": lobby.bot, "seconds": lobby.seconds, "rules": lobby.rules.duplicate()}
	changed.emit()


func _on_host_changed(who: String) -> void:
	if guest != null and int(guest.lobby.get("host", -2)) == my_seat():
		_notice("You now run the table")
	else:
		_notice("%s now runs the table" % who if who != "" else "The table has a new owner")
	table_changed.emit()


func _notice(text: String) -> void:
	var now := Time.get_ticks_msec()
	if text == _last_notice and now - _last_notice_at < 2000:
		return
	_last_notice = text
	_last_notice_at = now
	notice.emit(text)


func _on_error(reason: String) -> void:
	var message := Reach.explain(reason, relay_seen, not is_owner) if kind == "internet" else friendly(reason)
	if _handing:
		_handing = false
		shutdown(true)
		ended.emit("")
		return
	if guest != null and guest.joined:
		_notice(message)
		return
	if state == "connecting" and not _return_plan.is_empty():
		if _next_return_step():
			return
	if state == "connecting" or state == "waiting":
		var m := message if (message != reason or kind == "internet") else "Could not reach the table. Are you on the same Wi-Fi?"
		shutdown(true)
		ended.emit(m)
	elif state in ["lobby", "table"]:
		if _reconnect_at == 0 and kind == "nearby" and guest != null and guest.token != "" and not is_owner and not _endpoint.is_empty():
			_lost_at = Time.get_ticks_msec()
			_reconnect_tries = 0
			_reconnect_at = _lost_at + 1200
			_notice("Connection lost, trying to get back")
		elif _reconnect_at == 0:
			var m2 := message
			shutdown(true)
			ended.emit(m2)


func _try_reconnect(now: int) -> void:
	_reconnect_tries += 1
	if _reconnect_tries > 25 or guest == null:
		shutdown(true)
		ended.emit("The table could not be reached any more.")
		return
	_reconnect_at = now + 2000
	reconnect()


## Brings this phone back to its seat with the token it was given (after a lost link, or the app coming back from the background).
func reconnect() -> void:
	if kind != "nearby" or guest == null or guest.joined or is_owner or _endpoint.is_empty() or guest.token == "" or not guest.recovery_endpoint().is_empty():
		return
	guest.connect_code(Net.join_code(_endpoint.address, _endpoint.port), my_name, -1, guest.token)


# --- actions of the lobby -----------------------------------------------------------------------------------

func choose_seat(seat: int) -> void:
	if guest != null and guest.joined:
		guest.choose_seat(seat)
		seat_wish = seat


func swap(a: int, b: int) -> void:
	if guest != null and guest.joined:
		guest.swap(a, b)


func configure(level: int, seconds: int, rules: Dictionary) -> void:
	if guest != null and guest.joined and is_owner:
		var lobby := guest.lobby
		guest.configure(String(lobby.get("name", _table_name())), level, seconds, rules)


func start_match() -> void:
	if guest != null and guest.joined and is_owner:
		guest.start()


# --- leaving, handing over ----------------------------------------------------------------------------------

func other_humans() -> int:
	var n := 0
	if guest == null:
		return 0
	var mine := my_seat()
	var players: Array = guest.lobby.get("players", [])
	for i in range(players.size()):
		if i != mine and players[i].get("status") == "human":
			n += 1
	return n


## Leaves the table. The owner with other people present hands the table to the next person first.
func leave() -> void:
	if guest == null:
		shutdown(true)
		return
	if is_owner and host != null and other_humans() > 0 and guest.joined:
		_handing = true
		if guest.handoff():
			get_tree().create_timer(8.0).timeout.connect(func():
				if _handing:
					_handing = false
					shutdown(true)
					ended.emit(""))
			return
		_handing = false
	if guest.joined and not is_owner:
		guest.leave()
	shutdown(true)


func _on_handoff_offered() -> void:
	if kind == "internet":
		return              # the guest answers an offer over the relay by itself (no listener to open)
	# we are the next person in play order: take the table over
	var listener := TCP.new()
	if network.is_empty():
		network = local_network()
	if network.is_empty() or listener.listen(network.address) != OK or not guest.accept_handoff(listener):
		listener.close()
		_notice("Could not take the table over")


func _on_promoted(new_host: Host) -> void:
	host = new_host            # from now on this phone polls the table too (planned handoff, or the owner's phone vanished)
	is_owner = true
	if kind == "nearby":
		_endpoint = {"address": new_host.transport.address, "port": new_host.transport.port}
		code = Net.join_code(new_host.transport.address, new_host.transport.port)
	changed.emit()           # over the internet the invitation stays the same: the table is still in its room


func _on_redirected(address: String, port: int) -> void:
	# the table moved to another phone (or, for the old owner, to the next person)
	var old_owner := host != null and _handing
	if host != null:
		_retired.append(host)       # a demoted owner (planned handoff, or it lost a split): polled until it has sent everything
		host = null
		is_owner = false
	_endpoint = {"address": address, "port": port}
	code = Net.join_code(address, port)
	_reconnect_tries = 0
	guest.connect_code(code, my_name, -1, guest.token)
	if old_owner:
		# the old owner is a guest of the new table now, and leaves for good once the new table has accepted it
		guest.lobby_changed.connect(_after_handoff, CONNECT_ONE_SHOT)
	else:
		table_changed.emit()


## Over the internet the guest has already joined the table's new owner by itself; this phone only retires the host it ran.
func _on_redirected_endpoint(endpoint: Dictionary) -> void:
	if String(endpoint.get("kind", "")) != "relay":
		return
	var old_owner := host != null and _handing
	if host != null:
		_retired.append(host)
		host = null
		is_owner = false
	_reconnect_tries = 0
	if old_owner:
		guest.lobby_changed.connect(_after_handoff, CONNECT_ONE_SHOT)
	else:
		table_changed.emit()


func _after_handoff(_lobby: Dictionary) -> void:
	_handing = false
	if guest != null:
		guest.leave()
	get_tree().create_timer(0.4).timeout.connect(func():
		shutdown(true)
		ended.emit(""))


func shutdown(clear_resume := true) -> void:
	_reconnect_at = 0
	if not _opening.is_empty():
		_stale_tasks.append(int(_opening.task))
		_opening = {}
	if not _confirm.is_empty():
		_confirm.relay.call("close")
		_confirm = {}
	if table != null:
		table.detach()
		table = null
	if guest != null:
		for c: Dictionary in guest.lobby_changed.get_connections():
			guest.lobby_changed.disconnect(c.callable)
		guest.close()
		guest = null
	if host != null:
		host.close()
		_retired.append(host)
		host = null
	stop_search()
	state = "idle"
	is_owner = false
	_handing = false
	code = ""
	relay_seen = false
	_was_joined = false
	support.release_all()
	if clear_resume:
		_saved_text = ""
		DirAccess.remove_absolute(ProjectSettings.globalize_path(RESUME_FILE))


func _exit_tree() -> void:
	support.release_all()


# --- play again ----------------------------------------------------------------------------------------------

## After a match: the owner opens a new table with the same settings (play again starts when the same people are back), everyone
## else waits for a table with the same name to appear and joins their old seat.
func rematch(auto_start: bool, previous: Dictionary, wish: int, was_owner: bool) -> String:
	var kept := previous.duplicate(true)
	var people := 0
	for p: Dictionary in kept.get("players", []):
		people += int(p.get("status") == "human")
	var was_internet := kind == "internet"
	shutdown(true)
	settings_kept = {"name": String(kept.get("name", "Twenty-Nine")), "bot": int(kept.get("bot", 1)), "seconds": int(kept.get("seconds", 45)),
		"rules": kept.get("rules", _default_rules())}
	seat_wish = wish
	if was_internet:
		# the others cannot find a new table by name over the internet: the owner gets a new lobby with a new code to share
		if was_owner:
			expected_humans = 0
			return open_internet(int(settings_kept.bot), int(settings_kept.seconds), settings_kept.rules)
		return "The match is over. Ask the owner of the table for a new code to play again."
	if was_owner:
		var m := open_table(int(settings_kept.bot), int(settings_kept.seconds), settings_kept.rules)
		expected_humans = people if auto_start else 0
		return m
	follow_name = String(settings_kept.name)
	state = "waiting"
	var msg := start_search()
	return "" if msg == "" else "Waiting for the owner. " + msg


# --- coming back ----------------------------------------------------------------------------------------------

## The return token and the standby's endpoint stay on disk while a table runs, so that a killed app can offer "Back to your table".
## Both are deleted when the match ends or the player leaves (shutdown). Nothing else of the session is ever written.
func _save_return() -> void:
	if guest == null or guest.token == "" or not guest.joined:
		return
	var data := {"token": guest.token, "name": my_name, "endpoint": guest.recovery_endpoint(), "kind": kind,
		"code": code if (kind == "internet" or not is_owner) else "", "at": int(Time.get_unix_time_from_system())}
	var text := JSON.stringify({"token": data.token, "endpoint": data.endpoint, "code": data.code})
	if text == _saved_text:
		return
	_saved_text = text
	var f := FileAccess.open(RESUME_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(data))


static func saved_return() -> Dictionary:
	var f := FileAccess.open(RESUME_FILE, FileAccess.READ)
	if f == null:
		return {}
	var d: Variant = JSON.parse_string(f.get_as_text())
	if d is Dictionary and d.get("token") is String and Time.get_unix_time_from_system() - float(d.get("at", 0)) < 1800.0:
		return d
	return {}


func return_to_table() -> String:
	var d := saved_return()
	if d.is_empty():
		return "There is no table to come back to."
	shutdown(false)
	_return_plan = []
	if String(d.get("kind", "nearby")) == "internet":
		if not Reach.can_connect():
			return "Playing over the internet is not available any more in this version."
		if not Reach.has_network():
			return Reach.explain("", false, true)
		_return_plan.append({"kind": "relay", "code": String(d.get("code", "")), "token": String(d.token), "endpoint": d.get("endpoint", {})})
		kind = "internet"
		state = "connecting"
		is_owner = false
		support.keep_screen_on(true)
		return "" if _next_return_step() else "Could not reach the table."
	kind = "nearby"
	network = local_network()
	if network.is_empty():
		return "No Wi-Fi. Connect to the same Wi-Fi as the table."
	# first the owner it knew (quick when it is still there), then the standby it knew (the table may have a new owner since)
	if String(d.get("code", "")) != "":
		_return_plan.append({"kind": "code", "code": String(d.code), "token": String(d.token)})
	var endpoint: Variant = d.get("endpoint")
	if endpoint is Dictionary and not endpoint.is_empty():
		var ep: Dictionary = endpoint.duplicate()
		ep["port"] = int(ep.get("port", 0))
		ep["epoch"] = int(ep.get("epoch", 0))
		_return_plan.append({"kind": "recover", "endpoint": ep, "token": String(d.token)})
	state = "connecting"
	is_owner = false
	support.hold_multicast(true)
	support.keep_screen_on(true)
	return "" if _next_return_step() else "Could not reach the table."


func _next_return_step() -> bool:
	while not _return_plan.is_empty():
		var step: Dictionary = _return_plan.pop_front()
		if guest != null:
			for c: Dictionary in guest.error.get_connections():
				guest.error.disconnect(c.callable)
			guest.close()
		guest = _new_guest()
		var err := ERR_INVALID_PARAMETER
		if step.kind == "relay":
			code = Reach.plain(String(step.code))
			_endpoint = {}
			relay_seen = false
			var ep: Variant = step.get("endpoint", {})
			if code.length() != Reach.CODE_LENGTH:
				err = ERR_INVALID_PARAMETER
			elif ep is Dictionary and String(ep.get("kind", "")) == "relay" and String(ep.get("session", "")) != "":
				var ep2: Dictionary = ep.duplicate()
				ep2["epoch"] = int(ep2.get("epoch", 1))
				err = guest.recover(step.token, ep2, -1, code)          # a restarted app: the invitation was kept with the return token
			else:
				err = guest.connect_code(code, my_name, -1, step.token)
		elif step.kind == "code":
			code = step.code
			_endpoint = Net.decode_code(code)
			err = guest.connect_code(code, my_name, -1, step.token)
		else:
			err = guest.recover(step.token, step.endpoint)
		if err == OK:
			return true
	guest = null
	state = "idle"
	return false


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		_was_paused = true
		support.hold_multicast(false)
	elif what == NOTIFICATION_APPLICATION_RESUMED and _was_paused:
		_was_paused = false
		if state in ["lobby", "table", "connecting"] or searching:
			support.hold_multicast(true)
		if host != null:
			host.application_resumed()     # the owner's phone checks for a successor before it plays on
		for old: Host in _retired:
			old.application_resumed()
		if kind == "nearby" and guest != null and not guest.joined and state in ["lobby", "table"] and not is_owner and guest.recovery_endpoint().is_empty():
			_reconnect_tries = 0
			_reconnect_at = Time.get_ticks_msec() + 200
