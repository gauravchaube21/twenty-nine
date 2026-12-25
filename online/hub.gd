extends Node
## The screens for playing with friends (P2): your name, open or join a table, the lobby, waiting for a table to open again, and the
## question before leaving a table. The shell shows them as its "online" page and calls build(), back() and title(); everything that
## talks to other phones is in play.gd.

signal table_ready(table, seat: int)     # the match began: open the table
signal closed                            # back to the title

const Net = preload("res://net/net.gd")
const Play = preload("res://online/play.gd")
const Wire = preload("res://net/protocol.gd")
const Style = preload("res://ui/screens/style.gd")
const Reach = preload("res://online/reach.gd")
const SECONDS := [15, 30, 45, 60, 90, 120, 180]
const NAME_HINT := "Your friends see this name. You can change it any time."
const PRIVACY := "Messages are encrypted. The game runs on the owner's phone."

var shell                                # the Shell (CanvasLayer): style, skin, settings, draw_screen ...
var play: Play
var page := "choice"                     # name | choice | join | lobby | rules | wait | leaving
var message := ""                        # a line under the header (errors in the accent colour)
var message_bad := false
var swap_from := -1
var code_text := ""
var join_mode := "nearby"                # nearby | internet: which kind of table the join page is for
var found_label: Label                   # under the internet code field: what was found in the text
var name_edit: LineEdit
var code_edit: LineEdit
var list_box: VBoxContainer
var _first_name := false
var _message_until := 0


func setup(shell_: Node) -> void:
	shell = shell_
	play = Play.new()
	add_child(play)
	play.my_name = _saved_name()
	Net.table_key = Reach.parse_key(String(shell.settings.values.get("table_key", "")))
	play.changed.connect(_changed)
	play.started.connect(_started)
	play.ended.connect(_ended)
	play.notice.connect(_notice)
	_first_name = String(shell.settings.values.get("player_name", "")) == ""
	page = "name" if _first_name else "choice"
	if OS.get_cmdline_user_args().has("--net-script"):
		var driver: Node = (load("res://online/test_driver.gd") as GDScript).new()
		add_child(driver)
		driver.setup(self)


func _saved_name() -> String:
	var n := String(shell.settings.values.get("player_name", ""))
	return n if n != "" else "Player"


func title() -> String:
	match page:
		"name":
			return "Your name"
		"key":
			return "Table key"
		"join":
			return "Join a table"
		"lobby":
			return "Your table" if play.is_owner else "At the table"
		"rules":
			return "House rules"
		"wait":
			return "Waiting"
		"leaving":
			return "Leaving"
	return "Play with friends"


func back_label() -> String:
	return "Leave" if page in ["lobby", "wait"] else "Back"


## The header's Back. Returns true when the shell should draw again.
func back() -> void:
	match page:
		"name":
			if _first_name:
				_close()
			else:
				_go("choice")
		"key":
			_go("choice")
		"choice":
			_close()
		"join":
			play.stop_search()
			if play.state in ["connecting"]:
				play.shutdown(false)
			_go("choice")
		"rules":
			_go("lobby")
		"lobby", "wait":
			_leave()
		"leaving":
			pass


func _close() -> void:
	play.shutdown(false)
	closed.emit()


func _go(p: String, text := "", bad := false) -> void:
	page = p
	message = text
	message_bad = bad
	_message_until = Time.get_ticks_msec() + 6000 if text != "" else 0
	swap_from = -1
	if p == "join" and join_mode == "internet":
		play.stop_search()
	elif p == "join":
		var err := play.start_search()
		if err != "" and message == "":
			message = err if err.begins_with("No Wi-Fi") else "Nearby tables are not shown on this network. Use a code."
			message_bad = true
	elif p != "wait":
		play.stop_search()
	shell.draw_screen()


func _notice(text: String) -> void:
	message = text
	message_bad = false
	_message_until = Time.get_ticks_msec() + 4500
	if shell.session != null and is_instance_valid(shell.session) and shell.session.online:
		shell.session.ctl._toast(text, 3.0)
	elif page in ["lobby", "wait"]:
		shell.draw_screen()


func _process(_dt: float) -> void:
	if _message_until > 0 and Time.get_ticks_msec() > _message_until:
		_message_until = 0
		message = ""
		if page in ["choice", "lobby", "join", "wait"] and not is_instance_valid(shell.session) and not shell.routes.is_empty() and shell.routes.back() == "online":
			shell.draw_screen()


func _changed() -> void:
	if not (shell.routes.size() > 0 and shell.routes.back() == "online"):
		return
	if page == "join" and is_instance_valid(list_box):
		_fill_list()
		if play.state == "lobby":
			_go("lobby")
		return
	if page == "join" and play.state == "lobby":
		_go("lobby")
	elif page in ["lobby", "rules", "wait"] and play.state == "lobby":
		if page == "wait":
			page = "lobby"
		shell.draw_screen()
	elif page == "choice" and play.state == "lobby":
		_go("lobby")


func _started(table) -> void:
	table_ready.emit(table, play.my_seat())


func _ended(text: String) -> void:
	if is_instance_valid(shell.session):
		shell.dispose_session()
	if text == "":
		shell.routes.assign(["title"])
		closed.emit()
		return
	var again := "join" if page == "join" else "choice"
	shell.routes.assign(["title", "online"])
	_go(again, text, true)


## After a match: play again (same settings, the same people when they are back) or the lobby.
func after_match(choice: String) -> void:
	var previous: Dictionary = play.guest.lobby.duplicate(true) if play.guest != null else {}
	var wish := play.my_seat()
	var owner_now := play.is_owner
	shell.dispose_session()
	shell.routes.assign(["title", "online"])
	var err := play.rematch(choice == "again", previous, wish, owner_now)
	if err != "":
		_go("choice", err, true)
	elif owner_now:
		_go("lobby", "")
	else:
		_go("wait", "")


func _leave() -> void:
	var owner_with_others := play.is_owner and play.other_humans() > 0
	play.leave()
	if play.state == "idle" and not owner_with_others:
		shell.routes.assign(["title"])
		closed.emit()
	elif owner_with_others and play.state != "idle":
		_go("leaving")


## Leaving a table in progress (asked for first): the page of the pause menu.
func build_leave(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var box := style.column(16)
	box.custom_minimum_size.x = 1000
	var text := "You run this table. If you leave, the next person takes it over and the match goes on." if play.is_owner and play.other_humans() > 0 \
		else ("You are the only person here. Leaving closes the table." if play.is_owner else "A bot plays your seat. You can come back with the same code for a little while.")
	var l := style.label(text, 40)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(l)
	var go: Button = shell.add_button(box, "Leave the table", func():
		shell.routes.clear()
		shell.draw_screen()
		_leave_from_table(), true)
	go.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	shell.add_button(box, "Stay", shell.go_back)
	var frame: PanelContainer = style.block(box)
	frame.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	body.add_child(frame)


func _leave_from_table() -> void:
	var owner_with_others := play.is_owner and play.other_humans() > 0
	play.leave()
	if is_instance_valid(shell.session) and (play.state == "idle" or not owner_with_others):
		shell.dispose_session()
		shell.routes.assign(["title"])
		shell.draw_screen()
		closed.emit()
	elif owner_with_others:
		shell.routes.assign(["title", "online"])
		_go("leaving")


# --- pages ---------------------------------------------------------------------------------------------

func build(body: VBoxContainer) -> void:
	var style: Style = shell.style
	if message != "":
		var m := style.label(message, 36)
		m.add_theme_color_override("font_color", shell.skin.col("acc") if message_bad else shell.skin.col("fg"))
		m.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		m.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body.add_child(m)
	match page:
		"name":
			_build_name(body)
		"key":
			_build_key(body)
		"choice":
			_build_choice(body)
		"join":
			_build_join(body)
		"lobby":
			_build_lobby(body)
		"rules":
			_build_rules(body)
		"wait":
			_build_wait(body)
		"leaving":
			body.add_child(style.label("Handing the table over…", 48, true))


func _build_name(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var skin: GameTheme = shell.skin
	var box := style.column(18)
	box.custom_minimum_size.x = 1100
	box.add_child(style.label("What should your friends call you?", 46, true))
	name_edit = _line_edit(play.my_name, 64, 30)
	name_edit.placeholder_text = "Player"
	box.add_child(name_edit)
	var hint := style.label(NAME_HINT, 34)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)
	var go: Button = shell.add_button(box, "Continue", func():
		var v := PlayerNames.validate(name_edit.text)
		var n := String(v["text"]) if v["ok"] else ""
		if n == "":
			n = "Player"
		if not v["ok"] or not Wire.valid_name(n):
			hint.text = String(v["error"]) if not v["ok"] else "That name cannot be used."
			hint.add_theme_color_override("font_color", skin.col("acc"))
			return
		play.my_name = n
		shell.settings.values["player_name"] = n
		shell.persist_settings()
		_first_name = false
		_go("choice"), true)
	go.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_edit.text_submitted.connect(func(_t): go.pressed.emit())
	var frame: PanelContainer = style.block(box)
	frame.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	body.add_child(frame)


## The key that opens tables over the internet. It is entered once, stays on this phone and is never shown again. Joining needs no key.
func _build_key(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var skin: GameTheme = shell.skin
	var box := style.column(14)
	box.custom_minimum_size.x = 1200
	var how := style.label("To open a table over the internet you need the key of the relay's owner: 24 letters and numbers. You enter it once. To join a friend's table you need no key, only the code.", 34)
	how.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(how)
	var edit := _line_edit("", 46, 60)
	edit.placeholder_text = "ABCD EFGH JKLM NPQR STUV WXYZ"
	edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(edit)
	var state := style.label("A key is saved on this phone. Enter a new one to replace it." if Net.table_key != "" else "", 34)
	state.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(state)
	var tools := style.row(12)
	box.add_child(tools)
	var paste_b: Button = shell.add_button(tools, "Paste", func(): edit.text = DisplayServer.clipboard_get().strip_edges().left(60))
	paste_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if Net.table_key != "":
		var forget: Button = shell.add_button(tools, "Remove key", func(): _store_key(""))
		forget.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var save: Button = shell.add_button(tools, "Save", func():
		var k := Reach.parse_key(edit.text)
		if k == "":
			state.text = "That key does not look right. It has 24 letters and numbers, without 0, O, 1 and I."
			state.add_theme_color_override("font_color", skin.col("acc"))
			return
		_store_key(k), true)
	save.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.text_submitted.connect(func(_t): save.pressed.emit())
	var frame: PanelContainer = style.block(box)
	frame.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	body.add_child(frame)


func _store_key(k: String) -> void:
	Net.table_key = k
	shell.settings.values["table_key"] = k
	shell.persist_settings()
	_go("choice", "The table key is saved. You can now open a table over the internet." if k != "" else "The table key is removed from this phone.")


func _line_edit(text: String, size: int, limit: int) -> LineEdit:
	var skin: GameTheme = shell.skin
	var le := LineEdit.new()
	le.text = text
	le.max_length = limit
	le.custom_minimum_size = Vector2(0, 120)
	le.add_theme_font_override("font", skin.body_font)
	le.add_theme_font_size_override("font_size", size)
	le.add_theme_color_override("font_color", skin.col("fg"))
	le.add_theme_color_override("font_placeholder_color", Color(skin.col("fg"), 0.45))
	le.add_theme_color_override("caret_color", skin.col("acc"))
	var fs := StyleBoxFlat.new()
	fs.bg_color = Color(0, 0, 0, 0.3)
	fs.set_corner_radius_all(18)
	fs.set_border_width_all(2)
	fs.border_color = Color(skin.col("acc"), 0.6)
	fs.content_margin_left = 22
	fs.content_margin_right = 22
	le.add_theme_stylebox_override("normal", fs)
	var ff: StyleBoxFlat = fs.duplicate()
	ff.border_color = skin.col("acc")
	ff.set_border_width_all(4)
	le.add_theme_stylebox_override("focus", ff)
	le.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	return le


func _build_choice(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var skin: GameTheme = shell.skin
	var network := Play.local_network()
	var internet := Reach.available()
	var row := style.row(24)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(row)
	var open_help := "You run the game on this phone. Friends join you, bots fill the empty seats."
	var join_help := "Find a table on this network, or type or paste the code of one."
	for spec: Array in [["Open a table", open_help, _open, _open_internet], ["Join a table", join_help, _join, _join_internet]]:
		var contents := style.column(12)
		var tile: PanelContainer = style.block(contents)
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(tile)
		contents.add_child(style.label(spec[0], 60, true))
		var help := style.label(spec[1], 36)
		help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		help.custom_minimum_size.y = 150
		contents.add_child(help)
		var primary: bool = spec[0] == "Open a table"
		if internet:
			var ways := style.row(12)
			contents.add_child(ways)
			var near: Button = shell.add_button(ways, "Nearby", spec[2], primary)
			near.custom_minimum_size.y = 150
			near.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var far: Button = shell.add_button(ways, "Over the internet", spec[3])
			far.custom_minimum_size.y = 150
			far.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			far.add_theme_font_size_override("font_size", 34)
		else:
			var b: Button = shell.add_button(contents, spec[0], spec[2], primary)
			b.custom_minimum_size.y = 150
	var hint_text := "Nearby: everyone on the same Wi-Fi, or on the hotspot of one phone; nothing goes through the internet."
	if internet:
		hint_text += "\nOver the internet: through an encrypted relay, with a code of 16 letters and numbers. " + PRIVACY
	else:
		hint_text = "Everyone on the same Wi-Fi, or on the hotspot of one phone. Nothing goes through the internet."
	var hint := style.label(hint_text, 34 if internet else 36)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(hint)
	if network.is_empty() and message.is_empty():      # otherwise the message above already says it
		var warn := style.label("No Wi-Fi found. Nearby play needs a Wi-Fi network, or the hotspot of one phone." + ("" if not internet else " Over the internet works with mobile data too."), 36)
		warn.add_theme_color_override("font_color", skin.col("acc"))
		warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		body.add_child(warn)
	var bottom := style.row(16)
	body.add_child(bottom)
	var who: Button = shell.add_button(bottom, "Your name: %s" % play.my_name, func(): _go("name"))
	who.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if internet:
		var key_b: Button = shell.add_button(bottom, "Table key", func(): _go("key"))
		key_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if not Play.saved_return().is_empty():
		var back_btn: Button = shell.add_button(bottom, "Back to your table", _return)
		back_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL


func _open_internet() -> void:
	if Net.relay_key() == "" and Reach.can_connect():
		_go("key")
		return
	var level := clampi(int(shell.settings.values.get("level", 1)), 0, 3)
	var err := play.open_internet(level, 45)
	if err != "":
		_go("choice", err, true)
		return
	_go("lobby", Reach.status_line(false, false))


func _open() -> void:
	var level := clampi(int(shell.settings.values.get("level", 1)), 0, 3)
	var err := play.open_table(level, 45)
	if err != "":
		_go("choice", err, true)
		return
	_go("lobby")


func _join() -> void:
	join_mode = "nearby"
	_go("join")


func _join_internet() -> void:
	join_mode = "internet"
	_go("join")


func _return() -> void:
	var err := play.return_to_table()
	if err != "":
		_go("choice", err, true)
	else:
		join_mode = "internet" if play.kind == "internet" else "nearby"
		_go("join", "Coming back to your table…")


func _build_join(body: VBoxContainer) -> void:
	if join_mode == "internet":
		_build_join_internet(body)
		return
	var style: Style = shell.style
	var skin: GameTheme = shell.skin
	var connecting := play.state == "connecting"
	var row := style.row(24)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(row)
	var left := style.column(12)
	var left_frame: PanelContainer = style.block(left)
	left_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(left_frame)
	left.add_child(style.label("Tables nearby", 46, true))
	list_box = style.column(12)
	left.add_child(list_box)
	_fill_list()
	var right := style.column(12)
	var right_frame: PanelContainer = style.block(right)
	right_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(right_frame)
	right.add_child(style.label("Enter a code", 46, true))
	code_edit = _code_field(right, "ABCDE FGHIJ", 72)
	var tools := style.row(12)
	right.add_child(tools)
	var paste_b: Button = shell.add_button(tools, "Paste", _paste)
	paste_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var go: Button = shell.add_button(tools, "Joining…" if connecting else "Join", func(): _join_code(code_edit.text), true)
	go.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	go.disabled = connecting
	code_edit.text_submitted.connect(func(t: String): _join_code(t))
	var hint := style.label("The code is on the screen of the person who opened the table.", 34)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(hint)
	if connecting:
		var stop: Button = shell.add_button(right, "Cancel", func():
			play.shutdown(false)
			_go("join"))
		stop.size_flags_horizontal = Control.SIZE_EXPAND_FILL


## The one field for every kind of code: small letters, spaces and dashes do not matter, a whole pasted message works.
func _code_field(parent: Control, placeholder: String, size: int) -> LineEdit:
	var le := _line_edit(code_text, size, 0)
	le.max_length = 0
	le.placeholder_text = placeholder
	le.alignment = HORIZONTAL_ALIGNMENT_CENTER
	le.text_changed.connect(func(t: String):
		code_text = t
		_show_found(t))
	parent.add_child(le)
	return le


func _paste() -> void:
	var t := DisplayServer.clipboard_get().replace("\n", " ").replace("\r", " ").strip_edges()
	if not is_instance_valid(code_edit):
		return
	code_edit.text = t
	code_text = t
	_show_found(t)


func _show_found(t: String) -> void:
	if not is_instance_valid(found_label):
		return
	var found := Reach.parse(t)
	match String(found.kind):
		"internet":
			found_label.text = "Code found: %s" % Reach.grouped(String(found.code))
		"nearby":
			found_label.text = "Nearby code found: %s %s" % [String(found.code).left(5), String(found.code).right(5)]
		_:
			found_label.text = "" if t.strip_edges() == "" else "No code found yet."


func _build_join_internet(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var connecting := play.state == "connecting"
	var box := style.column(14)
	box.custom_minimum_size.x = 1200
	box.add_child(style.label("Join over the internet", 52, true))
	var how := style.label("Enter the code of the table. Capitals, small letters and spaces do not matter, and you can paste a whole message that contains it.", 34)
	how.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(how)
	code_edit = _code_field(box, "ABCD EFGH JKLM NPQR", 64)
	found_label = style.label("", 34)
	box.add_child(found_label)
	_show_found(code_text)
	var tools := style.row(12)
	box.add_child(tools)
	var paste_b: Button = shell.add_button(tools, "Paste", _paste)
	paste_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var go: Button = shell.add_button(tools, "Joining…" if connecting else "Join", func(): _join_code(code_edit.text), true)
	go.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	go.disabled = connecting
	code_edit.text_submitted.connect(func(t: String): _join_code(t))
	if connecting:
		var wait := style.label(Reach.status_line(false, false), 36)
		wait.add_theme_color_override("font_color", shell.skin.col("acc"))
		box.add_child(wait)
		var stop: Button = shell.add_button(box, "Cancel", func():
			play.shutdown(false)
			_go("join"))
		stop.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var privacy := style.label(PRIVACY, 32)
	privacy.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(privacy)
	var frame: PanelContainer = style.block(box)
	frame.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	body.add_child(frame)


func _fill_list() -> void:
	if not is_instance_valid(list_box):
		return
	var style: Style = shell.style
	for c in list_box.get_children():
		list_box.remove_child(c)
		c.queue_free()
	var entries: Array = play.found.values()
	entries.sort_custom(func(a, b): return String(a.name) < String(b.name))
	if entries.is_empty():
		var wait := style.label("Looking for tables on this network…\nSame Wi-Fi, or the hotspot of one phone.", 36)
		wait.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		wait.custom_minimum_size.y = 150
		list_box.add_child(wait)
		return
	for e: Dictionary in entries:
		var b: Button = style.button(String(e.name), func():
			_join_code(_net_code(e)), false)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size.y = 130
		list_box.add_child(b)


func _net_code(entry: Dictionary) -> String:
	return load("res://net/net.gd").join_code(String(entry.address), int(entry.port))


func _join_code(text: String) -> void:
	if play.state == "connecting":
		return
	var found := Reach.parse(text)
	var err := ""
	match String(found.kind):
		"internet":
			join_mode = "internet"
			err = play.join_internet(String(found.code))
		"nearby":
			join_mode = "nearby"
			err = play.join_code(String(found.code))
		_:
			err = "That code does not look right. A table over the internet has a code of 16 letters and numbers, a nearby table one of 10."
	if err != "":
		_go("join", err, true)
		return
	_go("join", "Joining…" if found.kind == "nearby" else Reach.status_line(false, false))


func _build_wait(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var box := style.column(16)
	var l := style.label("Waiting for %s to open the table again…" % _owner_name_hint(), 46, true)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 1100
	box.add_child(l)
	var hint := style.label("You join your old seat as soon as it appears on this network.", 36)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)
	var frame: PanelContainer = style.block(box)
	frame.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	body.add_child(frame)


func _owner_name_hint() -> String:
	var n := String(play.follow_name)
	return n.trim_suffix("'s table") if n.ends_with("'s table") else (n if n != "" else "the owner")


# --- the lobby -------------------------------------------------------------------------------------------------

func _build_lobby(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var skin: GameTheme = shell.skin
	if play.guest == null or play.guest.lobby.is_empty():
		body.add_child(style.label("Opening the table…", 48, true))
		return
	var lobby: Dictionary = play.guest.lobby
	var owner_view: bool = play.is_owner
	var row := style.row(28)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(row)
	# the table seen from above
	var left := style.column(10)
	row.add_child(left)
	var stage := _seat_stage(lobby)
	left.add_child(stage)
	var legend := Control.new()
	legend.custom_minimum_size = Vector2(780, 56)
	legend.mouse_filter = Control.MOUSE_FILTER_IGNORE
	legend.draw.connect(func():
		var us_w := skin.body_font.get_string_size("US: you and your partner", HORIZONTAL_ALIGNMENT_LEFT, -1, 32).x
		_draw_shape(legend, 0, Vector2(20, 28), 12.0, skin.side_color(0))
		legend.draw_string(skin.body_font, Vector2(44, 40), "US: you and your partner", HORIZONTAL_ALIGNMENT_LEFT, -1, 32, skin.col("fg"))
		_draw_shape(legend, 1, Vector2(44 + us_w + 56, 28), 12.0, skin.side_color(1))
		legend.draw_string(skin.body_font, Vector2(44 + us_w + 80, 40), "THEM: the others", HORIZONTAL_ALIGNMENT_LEFT, -1, 32, skin.col("fg")))
	left.add_child(legend)
	var where := "Over the internet. " if play.kind == "internet" else "Same Wi-Fi, or the hotspot of one phone. "
	var tip := style.label(where + "Tap a free seat to move." + (" Tap a person, then another seat, to swap." if owner_view else ""), 32)
	tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tip.custom_minimum_size.x = 780
	left.add_child(tip)
	# the settings
	var right := style.column(12)
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(right)
	var code_box := style.column(2)
	right.add_child(style.block(code_box))
	if play.kind == "internet":
		code_box.add_child(style.label("Table code, over the internet", 32))
		# two lines of two groups: large, and narrow enough for the right column at 4:3 (1440 wide)
		var lines := Reach.grouped_two_lines(play.code)
		var big := style.label(lines, _fit_size(lines.split("\n")[0], skin.display_font, 80, 400.0), true)
		big.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		big.custom_minimum_size.x = 0
		code_box.add_child(big)
		var ways := style.row(12)
		code_box.add_child(ways)
		var share_b: Button = shell.add_button(ways, "Share", _share_code, true)      # the first focus: the page stays at the top
		share_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		share_b.custom_minimum_size.y = 96
		var copy_b: Button = style.button("Copy", _copy_code)
		copy_b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		copy_b.custom_minimum_size.y = 96
		ways.add_child(copy_b)
		var enc := style.label(PRIVACY, 28)
		enc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		enc.custom_minimum_size.x = 280
		enc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		code_box.add_child(enc)
	else:
		code_box.add_child(style.label("Table code", 32))
		var shown_code := play.code
		var code_label := style.label(shown_code.left(5) + " " + shown_code.right(5) if shown_code.length() == 10 else shown_code, 80, true)
		code_box.add_child(code_label)
	right.add_child(style.label("Bots play empty seats" if owner_view else "Bots play empty seats: " + shell.LEVELS[clampi(int(lobby.bot), 0, 3)], 34))
	if owner_view:
		var levels := style.row(8)
		right.add_child(levels)
		for i in range(4):
			var b: Button = style.button(shell.LEVELS[i], func(): _set_options(i, int(lobby.seconds), lobby.rules), int(lobby.bot) == i)
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.add_theme_font_size_override("font_size", 32)
			levels.add_child(b)
	var time_row := style.row(10)
	right.add_child(time_row)
	var tl := style.label("Turn time", 36)
	tl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	time_row.add_child(tl)
	if owner_view:
		var idx := maxi(SECONDS.find(int(lobby.seconds)), 0)
		var minus: Button = style.button("−", func(): _set_options(int(lobby.bot), SECONDS[maxi(idx - 1, 0)], lobby.rules))
		minus.custom_minimum_size.x = 120
		minus.accessibility_name = "Shorter turn time"
		time_row.add_child(minus)
	var sec := style.label("%d s" % int(lobby.seconds), 44)
	sec.custom_minimum_size.x = 150
	sec.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sec.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	time_row.add_child(sec)
	if owner_view:
		var idx2 := maxi(SECONDS.find(int(lobby.seconds)), 0)
		var plus: Button = style.button("+", func(): _set_options(int(lobby.bot), SECONDS[mini(idx2 + 1, SECONDS.size() - 1)], lobby.rules))
		plus.custom_minimum_size.x = 120
		plus.accessibility_name = "Longer turn time"
		time_row.add_child(plus)
	var on := 0
	for k: String in lobby.rules:
		on += int(bool(lobby.rules[k]))
	var rules_btn: Button = shell.add_button(right, "House rules  ·  %d on" % on, func(): _go("rules"))
	rules_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var humans := play.humans()
	var start: Button
	var why := ""
	if owner_view:
		start = shell.add_button(right, "Start the game", func(): play.start_match(), true)
		if humans < 2:
			start.disabled = true
			why = "Waiting for a second person. They can join with the code above."
	else:
		start = shell.add_button(right, "Waiting for %s to start" % _host_name(lobby), Callable(), true)
		start.disabled = true
	start.custom_minimum_size.y = 130
	if why != "":
		var w := style.label(why, 32)
		w.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		w.add_theme_color_override("font_color", skin.col("acc"))
		right.add_child(w)


func _fit_size(text: String, font: Font, size: int, width: float) -> int:
	while size > 40 and font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x > width:
		size -= 2
	return size


func _share_code() -> void:
	if play.code == "":
		return
	if not Reach.share(Reach.share_text(play.code)):
		_copy_code()
		_notice("Sharing is not available here. The code is copied: paste it into a message.")


func _copy_code() -> void:
	if play.code == "":
		return
	DisplayServer.clipboard_set(Reach.grouped(play.code))
	if is_instance_valid(shell):
		_notice("Code copied")


func _host_name(lobby: Dictionary) -> String:
	var h := int(lobby.get("host", -1))
	return String(lobby.players[h].name) if h >= 0 and h < 4 and String(lobby.players[h].name) != "" else "the owner"


func _set_options(level: int, seconds: int, rules: Dictionary) -> void:
	play.configure(level, seconds, rules)
	shell.settings.values["level"] = level
	shell.persist_settings()


func _build_rules(body: VBoxContainer) -> void:
	var style: Style = shell.style
	var lobby: Dictionary = play.guest.lobby if play.guest != null else {}
	if lobby.is_empty():
		_go("lobby")
		return
	var owner_view: bool = play.is_owner
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 16)
	grid.add_theme_constant_override("v_separation", 12)
	body.add_child(grid)
	for key: String in shell.HOUSE_RULES:
		var rule: Array = shell.HOUSE_RULES[key]
		var contents := style.column(2)
		var hint := style.label(rule[1], 34)
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		var rules_now: Dictionary = lobby.rules
		var action: Button = style.button("%s  ·  %s" % [rule[0], "On" if rules_now[key] else "Off"], Callable())
		action.alignment = HORIZONTAL_ALIGNMENT_LEFT
		action.disabled = not owner_view
		action.pressed.connect(func():
			var copy: Dictionary = rules_now.duplicate()
			copy[key] = not copy[key]
			_set_options(int(lobby.bot), int(lobby.seconds), copy))
		contents.add_child(action)
		contents.add_child(hint)
		var cell: PanelContainer = style.block(contents)
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(cell)
	if not owner_view:
		body.add_child(style.label("Only the owner of the table can change the rules.", 34))


## The table from above: four seats, you at the bottom, your partner opposite.
func _seat_stage(lobby: Dictionary) -> Control:
	var skin: GameTheme = shell.skin
	var me := play.my_seat()
	var stage := Control.new()
	stage.custom_minimum_size = Vector2(780, 640)
	stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage.draw.connect(func():
		var felt := Color(skin.col("panel").lightened(0.16), 0.97)
		var sb := StyleBoxFlat.new()
		sb.bg_color = felt
		sb.set_corner_radius_all(150)
		sb.border_color = Color(skin.col("acc"), 0.55)
		sb.set_border_width_all(4)
		stage.draw_style_box(sb, Rect2(100, 100, 580, 440))
		var inner := StyleBoxFlat.new()
		inner.bg_color = Color(skin.col("panel").darkened(0.15), 0.55)
		inner.set_corner_radius_all(110)
		stage.draw_style_box(inner, Rect2(150, 150, 480, 340))
		var title_text := String(lobby.get("name", ""))
		stage.draw_string(skin.body_font, Vector2(150, 326), title_text, HORIZONTAL_ALIGNMENT_CENTER, 480, 36, Color(skin.col("fg"), 0.8)))
	var spots := [Vector2(250, 510), Vector2(500, 255), Vector2(250, 0), Vector2(0, 255)]   # by relative seat
	for rel in range(4):
		var seat := (me + rel) % 4
		stage.add_child(_seat_tile(lobby, seat, rel, spots[rel]))
	return stage


func _seat_tile(lobby: Dictionary, seat: int, rel: int, at: Vector2) -> Button:
	var skin: GameTheme = shell.skin
	var p: Dictionary = lobby.players[seat]
	var me := play.my_seat()
	var who := String(p.get("name", ""))
	var status := String(p.get("status", "bot"))
	var is_free := who == ""
	var tile := Button.new()
	tile.position = at
	tile.size = Vector2(280, 130)
	tile.custom_minimum_size = Vector2(280, 130)
	tile.focus_mode = Control.FOCUS_NONE
	var mine := seat == me
	var picked := seat == swap_from
	var fill := Color(skin.col("panel").darkened(0.1), 0.98) if not is_free else Color(skin.col("panel"), 0.72)
	var edge := skin.col("acc") if (mine or picked) else Color(skin.col("acc"), 0.35)
	for st in ["normal", "hover", "pressed", "disabled", "focus"]:
		var sbx := StyleBoxFlat.new()
		sbx.bg_color = fill.lightened(0.1) if st in ["hover", "pressed"] else fill
		sbx.set_corner_radius_all(24)
		sbx.set_border_width_all(7 if picked else (4 if mine else 2))
		sbx.border_color = Color(0.99, 0.96, 0.88) if picked else edge
		tile.add_theme_stylebox_override(st, sbx)
	var side := 0 if rel % 2 == 0 else 1
	var line2 := ""
	if mine:
		line2 = "You" + ("  ·  Owner" if int(lobby.host) == seat else "")
	elif is_free:
		line2 = "Bot  ·  %s" % shell.LEVELS[clampi(int(lobby.bot), 0, 3)]
	elif status == "grace":
		line2 = "Away"
	else:
		line2 = "Owner" if int(lobby.host) == seat else "Friend"
	var shown_name := who if who != "" else "Bot"
	tile.draw.connect(func():
		_draw_shape(tile, side, Vector2(38, 44), 14.0, skin.side_color(side))
		var font := skin.body_font
		var col: Color = skin.col("fg") if not is_free else Color(skin.col("fg"), 0.75)
		tile.draw_string(font, Vector2(66, 58), _fit(shown_name, font, 36, 200.0), HORIZONTAL_ALIGNMENT_LEFT, -1, 36, col)
		tile.draw_string(font, Vector2(24, 106), line2, HORIZONTAL_ALIGNMENT_LEFT, 240, 32, Color(skin.col("fg"), 0.8)))
	tile.pressed.connect(func():
		Audio.sfx("button")
		_tap_seat(seat))
	tile.accessibility_name = "Seat %d, %s, %s" % [rel + 1, shown_name, line2]
	return tile


func _fit(text: String, font: Font, size: int, width: float) -> String:
	if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x <= width:
		return text
	var n := text.length()
	while n > 1:
		n -= 1
		var s := text.substr(0, n) + "…"
		if font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x <= width:
			return s
	return "…"


func _draw_shape(ci: CanvasItem, side: int, c: Vector2, r: float, col: Color) -> void:
	if side == 0:
		ci.draw_circle(c, r, col)
	else:
		ci.draw_colored_polygon(PackedVector2Array([c + Vector2(0, -r * 1.2), c + Vector2(r * 1.2, 0), c + Vector2(0, r * 1.2), c + Vector2(-r * 1.2, 0)]), col)


func _tap_seat(seat: int) -> void:
	var lobby: Dictionary = play.guest.lobby
	var p: Dictionary = lobby.players[seat]
	var me := play.my_seat()
	var free := String(p.get("name", "")) == ""
	if play.is_owner:
		if swap_from < 0:
			if free:
				play.choose_seat(seat)
			else:
				swap_from = seat
				shell.draw_screen()
		elif seat == swap_from:
			swap_from = -1
			shell.draw_screen()
		else:
			play.swap(swap_from, seat)
			swap_from = -1
	elif free:
		play.choose_seat(seat)
	elif seat != me:
		_notice("That seat is taken.")
