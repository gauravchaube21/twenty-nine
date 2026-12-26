extends Node
## Scripted instance for the multi-instance check (debug runs only: --net-test --net-script). One instance per person:
##   --net-role host|guest  --net-name NAME  --net-file DIR (the code is passed through DIR/code.txt)  --net-seat N  --net-need N
##   --net-bot LEVEL  --net-secs S  --net-leave-at S  --net-die-at S  --net-return  --net-after again|lobby
##   --net-shots DIR --net-shot-at a,b,c (seconds after the table opened)   --net-quit-at S
## The driver only presses what a player presses (the hub's own functions) and prints "NET <name> ..." lines; it audits that no phone
## ever holds another person's card (an opponent's cards must all be placeholders until they are played).

var hub
var shell
var args: PackedStringArray
var name_ := "Player"
var role := "guest"
var dir := ""
var t_table := -1.0
var t0 := 0.0
var _shots: Array = []
var _shot_i := 0
var leaks := 0
var audits := 0
var _started := false
var _rejoin_done := false
var _hands_seen := 0
var _toasts_hooked := false
var _page_seen := ""
var _state_seen := ""
var _faked := false
var _lobby_shot_done := false
var _menu_done := false
var _end_shot := false
var _log_at := 0
var public := {}


func _arg(key: String, d := "") -> String:
	var i := args.find(key)
	return args[i + 1] if i >= 0 and i + 1 < args.size() else d


func setup(hub_: Node) -> void:
	hub = hub_
	shell = hub.shell
	args = OS.get_cmdline_user_args()
	name_ = _arg("--net-name", "Player")
	role = _arg("--net-role", "guest")
	dir = _arg("--net-file", "/tmp/net-test")
	DirAccess.make_dir_recursive_absolute(dir)
	for t in _arg("--net-shot-at", "").split(",", false):
		_shots.append(float(t))
	t0 = Time.get_ticks_msec() / 1000.0
	hub.play.started.connect(func(_t): _log("table started, seat %d" % hub.play.my_seat()))
	hub.play.ended.connect(func(m: String):
		_log("ended: '%s'" % m)
		_snap_after("ended", 0.6))
	hub.play.notice.connect(func(m: String): _log("notice: %s" % m))
	hub.play.table_changed.connect(func(): _log("table changed, owner now %s" % str(hub.play.is_owner)))
	if role != "screens":                # the screens check starts as a new player: no name yet
		shell.settings.values["player_name"] = name_
		hub.play.my_name = name_
	_run.call_deferred()


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0 - t0


func _log(text: String) -> void:
	print("NET %s %.1f %s" % [name_, _now(), text])


func _run() -> void:
	while not (shell.skin != null and is_instance_valid(shell.layout)):
		await get_tree().process_frame
	await get_tree().create_timer(0.5).timeout
	if role == "screens":
		_screens()
		return
	if role == "internet":
		_internet_screens()
		return
	if role == "host":
		await get_tree().process_frame
		hub.play.seat_wish = int(_arg("--net-seat", "-1"))
		var internet := "--net-internet" in args       # over the relay (--relay ws://127.0.0.1:PORT in debug runs)
		var rules := {}
		if _arg("--net-single", "") != "":                 # the single hand on, for 3 or 6 game points
			rules = TwentyNine.default_rules()
			rules["single_hand"] = true
			rules["single_points"] = int(_arg("--net-single"))
		var err: String = hub.play.open_internet(int(_arg("--net-bot", "1")), int(_arg("--net-secs", "45")), rules) if internet \
			else hub.play.open_table(int(_arg("--net-bot", "1")), int(_arg("--net-secs", "45")), rules)
		_log("open_%s -> '%s'" % ["internet" if internet else "table", err])
		hub._go("lobby")
		while hub.play.code == "":                      # the internet table's key is made on a worker thread
			await get_tree().create_timer(0.2).timeout
		var f := FileAccess.open(dir + "/code.txt", FileAccess.WRITE)
		f.store_string(hub.play.code)
		f.close()
		var need := int(_arg("--net-need", "2"))
		while hub.play.humans() < need:
			await get_tree().create_timer(0.3).timeout
		await get_tree().create_timer(float(_arg("--net-lobby-wait", "2.5"))).timeout
		_log("lobby: %s" % str(_names()))
		await _lobby_shot("lobby")
		if _arg("--net-swap", "") != "":
			var ab := _arg("--net-swap").split(":")
			hub.play.swap(int(ab[0]), int(ab[1]))
			await get_tree().create_timer(0.6).timeout
			_log("after swap: %s" % str(_names()))
		hub.play.start_match()
	else:
		var path := dir + "/code.txt"
		while not FileAccess.file_exists(path) or FileAccess.get_file_as_string(path).length() not in [10, 16]:
			await get_tree().create_timer(0.3).timeout
		var code := FileAccess.get_file_as_string(path)
		var wait := float(_arg("--net-delay", "0"))
		if wait > 0.0:
			await get_tree().create_timer(wait).timeout
		if "--net-return" in args:
			var m: String = hub.play.return_to_table()
			_log("return_to_table -> '%s'" % m)
		else:
			var found: Dictionary = preload("res://online/reach.gd").parse(code)       # the same reading of the code as the join screen
			var m2: String = hub.play.join_internet(String(found.code), int(_arg("--net-seat", "-1"))) if found.kind == "internet" \
				else hub.play.join_code(code, int(_arg("--net-seat", "-1")))
			_log("join -> '%s'" % m2)
		hub._go("join")


## A picture of whatever is on the screen (after `delay` seconds), named <name>_<tag>.png in the shots directory.
func _snap_after(tag: String, delay: float) -> void:
	var out := _arg("--net-shots", "")
	if out == "":
		return
	await get_tree().create_timer(delay).timeout
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("%s/%s_%s.png" % [out, name_, tag])
	_log("picture %s" % tag)


func _press(text: String) -> bool:
	var b := _find_button(shell.root, text)
	if b == null or b.disabled:
		return false
	b.pressed.emit()
	return true


func _find_button(n: Node, text: String) -> Button:
	if n is Button and (n as Button).text.begins_with(text) and (n as Button).is_visible_in_tree():
		return n
	for c in n.get_children():
		var r := _find_button(c, text)
		if r != null:
			return r
	return null


## The screens, one after the other, as a new player sees them (--net-role screens).
func _screens() -> void:
	await get_tree().create_timer(0.8).timeout
	await _snap_after("1_name", 0.3)
	await get_tree().create_timer(0.8).timeout
	_press("Continue")
	await get_tree().create_timer(0.6).timeout
	await _snap_after("2_choice", 0.2)
	await get_tree().create_timer(0.8).timeout
	hub.play.force_no_wifi = true
	hub._go("choice")
	await get_tree().create_timer(0.6).timeout
	_press("Open a table")
	await get_tree().create_timer(0.6).timeout
	await _snap_after("3_no_wifi", 0.2)
	await get_tree().create_timer(0.8).timeout
	hub.play.force_no_wifi = false
	hub._go("join")
	await get_tree().create_timer(4.5).timeout
	await _snap_after("4_join_nearby", 0.2)
	await get_tree().create_timer(0.8).timeout
	hub._join_code("ABCDE12")
	await get_tree().create_timer(0.6).timeout
	await _snap_after("5_bad_code", 0.2)
	await get_tree().create_timer(0.8).timeout
	hub._join_code(load("res://net/net.gd").join_code(hub.play.local_network().address, 7))
	await get_tree().create_timer(0.6).timeout
	await _snap_after("6_joining", 0.2)
	await get_tree().create_timer(6.5).timeout
	await _snap_after("7_unreachable", 0.2)
	await get_tree().create_timer(0.8).timeout
	# a real table on this network: take the entry from the list
	for e: Dictionary in hub.play.found.values():
		hub._join_code(hub._net_code(e))
		break
	await get_tree().create_timer(3.0).timeout
	await _snap_after("8_lobby_guest", 0.2)
	await get_tree().create_timer(4.0).timeout
	await _snap_after("9_lobby_guest_full", 0.2)


## The internet screens with a made-up address and made-up codes (--net-role internet --net-standin). Nothing is contacted: the stand-in
## address is a reserved name and the relay transport is only created when Net.relay_address() itself gives an address.
func _internet_screens() -> void:
	const Reach = preload("res://online/reach.gd")
	Reach.preview_standin = true
	var made_up := "ABCDEFGHJKLMNPQR"
	await get_tree().create_timer(0.5).timeout
	hub._go("choice")
	await _snap_after("i01_choice", 0.6)
	await get_tree().create_timer(0.4).timeout
	hub._open_internet()
	await _snap_after("i02_open_not_ready", 0.6)
	hub._join_internet()
	await _snap_after("i03_join_empty", 0.6)
	var pasted := "Join my table of Twenty-Nine: abcd efgh jklm npqr (a made-up code in a longer message)"
	hub.code_edit.text = pasted
	hub.code_text = pasted
	hub._show_found(pasted)
	await _snap_after("i04_join_pasted", 0.6)
	hub.play.state = "connecting"
	hub.play.kind = "internet"
	hub._go("join", Reach.status_line(false, false))
	await _snap_after("i05_connecting", 0.6)
	hub.play.state = "idle"
	var cases := [["i06_relay_down", "Internet table is unavailable", false], ["i07_no_table", "Internet table is unavailable", true],
		["i08_quota", "daily limit exceeded", false], ["i09_versions", "Protocol version mismatch: 3", false], ["i10_no_internet", "", false]]
	for c: Array in cases:
		Reach.force_offline = c[0] == "i10_no_internet"
		hub._go("join", Reach.explain(String(c[1]), bool(c[2]), true), true)
		await _snap_after(String(c[0]), 0.6)
	Reach.force_offline = false
	# a table on this machine's LAN, shown as an internet table: only the code and the wording are made up
	var err: String = hub.play.open_table(1, 45)
	_log("open_table (for the lobby picture) -> '%s'" % err)
	hub._go("lobby")
	while hub.play.state != "lobby":
		await get_tree().create_timer(0.2).timeout
	hub.play.code = "ABCDE23456"          # pictures show made-up codes only
	hub._go("lobby")
	await get_tree().create_timer(0.6).timeout
	await _snap_after("i11_lobby_nearby", 0.3)
	hub.play.kind = "internet"
	hub.play.code = made_up
	hub._go("lobby")
	await _snap_after("i12_lobby_internet", 0.6)
	hub._copy_code()
	await _snap_after("i13_lobby_copied", 0.6)
	_log("clipboard has a code: %s" % str(DisplayServer.clipboard_get().replace(" ", "") == made_up))
	var parsed := Reach.parse(DisplayServer.clipboard_get())
	_log("parse of the copied text: %s" % str(parsed.kind))
	hub.play.kind = "nearby"
	hub.play.shutdown(false)
	shell.routes.assign(["settings"])
	shell.draw_screen()
	await _snap_after("i14_settings", 0.6)
	get_tree().quit()


func _names() -> Array:
	var out := []
	if hub.play.guest != null:
		for p: Dictionary in hub.play.guest.lobby.get("players", []):
			out.append("%s/%s" % [p.name, p.status])
	return out


func _lobby_shot(tag: String) -> void:
	var out := _arg("--net-shots", "")
	if out == "":
		return
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("%s/%s_%s.png" % [out, name_, tag])


func _process(_dt: float) -> void:
	if hub == null or hub.play == null:
		return
	var st: String = hub.play.state
	if hub.page != _page_seen or st != _state_seen:
		_page_seen = hub.page
		_state_seen = st
		_log("page %s, state %s, humans %d" % [hub.page, st, hub.play.humans()])
	var exit_at := float(_arg("--net-exit-at", "-1"))
	if exit_at >= 0.0 and _now() >= exit_at:
		_log("exit")
		get_tree().quit()
	var lobby_shot := float(_arg("--net-lobby-shot-at", "-1"))
	if lobby_shot >= 0.0 and _now() >= lobby_shot and not _lobby_shot_done and hub.page == "lobby" and hub.play.state == "lobby":
		_lobby_shot_done = true
		_snap_after("lobby_full", 0.2)
	if st == "table" and is_instance_valid(shell.session) and shell.session.online:
		if t_table < 0.0:
			t_table = _now()
		_audit()
		var ctl = shell.session.ctl
		if not _toasts_hooked:
			_toasts_hooked = true
			ctl.noticed.connect(func(m: String): _log("toast: %s" % m))
		if ctl.hand_no != _hands_seen:
			_hands_seen = ctl.hand_no
			_log("hand %d, match score %s" % [_hands_seen, str(ctl.score)])
		var since := _now() - t_table
		while _shot_i < _shots.size() and since >= _shots[_shot_i]:
			_shot_now(_shot_i)
			_shot_i += 1
		var menu_at := float(_arg("--net-menu-at", "-1"))
		if menu_at >= 0.0 and since >= menu_at and not _menu_done:
			_menu_done = true
			_menu_shots()
		if ctl.get("finished") == true and not _end_shot:
			_end_shot = true
			_snap_after("match_end", 0.8)
		var fake := float(_arg("--net-fake-end-at", "-1"))
		if fake >= 0.0 and since >= fake and not _faked:
			_faked = true
			_log("match end shown (made up: the real match is too long to wait for)")
			ctl._match_end({"type": "match_end", "winner": 0})
		var die := float(_arg("--net-die-at", "-1"))
		if die >= 0.0 and since >= die:
			_log("killed")
			OS.kill(OS.get_process_id())
		var leave_at := float(_arg("--net-leave-at", "-1"))
		if leave_at >= 0.0 and since >= leave_at and not _rejoin_done:
			_rejoin_done = true
			_log("leaves (owner %s)" % str(hub.play.is_owner))
			shell.routes.clear()
			hub._leave_from_table()
		var quit_at := float(_arg("--net-quit-at", "-1"))
		if quit_at >= 0.0 and since >= quit_at:
			_log("quit; audits %d, leaks %d" % [audits, leaks])
			get_tree().quit()
	else:
		if t_table >= 0.0 and st != "table":
			pass
	var after := _arg("--net-after", "")
	if after != "" and is_instance_valid(shell.session) and shell.session.online:
		var ctl = shell.session.ctl
		if ctl.get("finished") == true and not ctl.left:
			ctl._continue = after == "again"
			ctl._second = after == "lobby"


func _menu_shots() -> void:
	shell.open_screen("pause")
	await get_tree().create_timer(0.8).timeout
	await _snap_after("menu_pause", 0.1)
	shell.open_screen("leave")
	await get_tree().create_timer(0.8).timeout
	await _snap_after("menu_leave", 0.1)
	shell.go_back()
	shell.go_back()


func _shot_now(i: int) -> void:
	var out := _arg("--net-shots", "")
	if out == "":
		return
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png("%s/%s_%02d.png" % [out, name_, i])
	_log("shot %d" % i)


func _audit() -> void:
	var ctl = shell.session.ctl
	var board = shell.session.board
	if board == null or ctl == null:
		return
	audits += 1
	var local: int = ctl.local_seat
	# what the table showed publicly (a marriage shows its king and queen, a seventh card is shown when the trump is asked for)
	while _log_at < ctl.hand_log.size():
		var e: Dictionary = ctl.hand_log[_log_at]
		_log_at += 1
		if "--net-events" in args and e.type in ["bid", "pass", "bid_won", "trump_set", "double", "play", "trick_won", "hand_end", "match_end", "redeal", "reveal", "marriage", "turn"]:
			_log("event %s seat %s" % [e.type, str(e.get("seat", ""))])
		if e.type == "hand_start":
			public.clear()
		elif e.type == "marriage" and ctl.trump_suit != "":
			public["K" + ctl.trump_suit] = true
			public["Q" + ctl.trump_suit] = true
		elif e.type == "reveal":
			public[String(e.get("card", ""))] = true
		elif e.type == "play":
			public[String(e.card)] = true
	for s in range(4):
		if s == local:
			continue
		for id in board.hands[s]:
			if not String(id).begins_with("hid_") and not public.has(String(id)):
				leaks += 1
				_log("LEAK: seat %d holds %s" % [s, id])
