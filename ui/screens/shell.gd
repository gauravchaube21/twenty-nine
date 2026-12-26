extends CanvasLayer

const TouchScroll = preload("res://ui/screens/touch_scroll.gd")
const Storage = preload("res://app/save.gd")
const Settings = preload("res://app/settings.gd")
const Stats = preload("res://app/stats.gd")
const Style = preload("res://ui/screens/style.gd")
const Session = preload("res://ui/screens/session.gd")
const Lesson = preload("res://ui/screens/lesson.gd")
const Packs = preload("res://app/packs.gd")
const NameSheetScript = preload("res://ui/screens/names_sheet.gd")
const Gate = preload("res://app/online_gate.gd")

const LEVELS := ["Easy", "Medium", "Hard", "Expert"]
const LEVEL_HELP := ["Learning the basics", "Counts jacks and nines", "Reads bids and tracks cards", "Plays out possible hands"]
const HOUSE_RULES := {
	"last_trick": ["Last trick +1", "The last trick earns a point. The highest bid is 29."],
	"match_bid": ["Match a bid", "An earlier bidder may match a later bid."],
	"forced_dealer": ["Force dealer to bid", "If all pass, the dealer takes the bid at 16."],
	"double": ["Double and redouble", "Defenders can play for 2 points. Bidders can raise it to 4."],
	"seventh": ["Seventh card", "The bidder can use their seventh card as secret trump."],
	"joker": ["Joker", "The bidder can choose to play with no trump."],
	"reverse": ["Reverse", "After reveal, 7 is high and J is low, with no trump suit."],
	"single_hand": ["Single hand", "Play alone against two. You need all eight tricks."],
	"under_half": ["Under half", "Missing the target by more than half doubles the loss."],
	"compulsory_ask": ["Must ask for trump", "If you cannot follow suit, you must ask before playing."],
}

var settings := Settings.new()
var stats := Stats.new()
var lesson := Lesson.new()
var session: Session
var skin: GameTheme
var style: Style
var faces_large := false
var faces_ready := false
var metadata := {}
var saved := {}
var routes: Array[String] = ["title"]
var root: Control
var layout: Control
var first_focus: Control
var idle_cards: Control
var backplate: Panel
var loading_cards: Array[Control] = []
var idle_time := 0.0
var draft_rules: Dictionary
var draft_level := 1
var draft_theme := ""
var show_rules := false
var busy := false
var storage_error := false
var error_label: Label
var names_sheet: Control
var home: HomeScreen
var home_return := ""               # the entry of the home screen that was used last: the focus returns to it
var fan_cache := {}                 # theme id -> [nine of hearts, jack of spades] for the fan on the home screen
var exit_failed := false            # saving at exit failed: the question offers Retry or Stay
var online: Node                    # the screens and the network of "Play with friends" (online/hub.gd), only when Gate.available()

static func theme_folders() -> Array[String]:
	return GameTheme.installed()

func _ready() -> void:
	layer = 30
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().quit_on_go_back = false
	get_viewport().size_changed.connect(_layout)
	for id in theme_folders():
		var data := Storage.read("res://themes/%s/theme.json" % id)
		if data.has("palette") and data.has("backdrop"):
			metadata[id] = data
	if metadata.is_empty():
		root = Label.new()
		root.text = "No table themes are installed."
		root.position = Vector2(48, 48)
		root.add_theme_font_size_override("font_size", 40)
		add_child(root)
		return
	settings.load_settings()
	saved = Storage.load_match(metadata.keys())
	stats.load_stats(saved.get("stats", {}))
	var id: String = settings.values.theme
	var args := OS.get_cmdline_user_args()
	var argument := args.find("--theme")
	if argument >= 0 and args.size() > argument + 1 and metadata.has(Storage.current_theme(args[argument + 1])):
		id = Storage.current_theme(args[argument + 1])
	if not metadata.has(id) or not Packs.has_theme(id):   # web: a theme pack not fetched yet
		id = metadata.keys()[0]
	settings.values.theme = id
	settings.apply_audio()
	await load_skin(id)
	draw_screen()
	if Gate.available() and "--net-script" in args:      # debug: scripted instance for the multi-instance check (online/test_driver.gd)
		open_online()

func load_skin(id: String) -> void:
	if skin != null and skin.id == id:
		return
	var nt: GameTheme = await fetch_theme(id)
	if nt != null:
		adopt(nt)

## Makes sure the theme's files are present (web: fetches its pack), then loads it. Null if the player gave up.
func fetch_theme(id: String) -> GameTheme:
	if not await Packs.ensure(self, id, name_of(id) + " table"):
		return null
	return await GameTheme.load_async(self, id)

func adopt(nt: GameTheme, faces_loaded := false) -> void:
	skin = nt
	style = Style.new(skin)
	faces_ready = faces_loaded
	faces_large = settings.values.large_indices
	Audio.set_theme_id(nt.id)
	if DisplayServer.get_name() != "headless":
		Audio.play_music(nt.id)

func prepare_faces() -> void:
	var large: bool = settings.values.large_indices
	if faces_ready and faces_large == large:
		return
	await FaceBank.load_all(self, skin, large)
	faces_ready = true
	faces_large = large

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		go_back()

func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		go_back()

func _process(delta: float) -> void:
	_watch += delta
	if _watch >= 0.5:
		_watch = 0.0
		check_interface()
	if not loading_cards.is_empty():
		idle_time += delta
		for i in loading_cards.size():
			var c := loading_cards[i]
			if is_instance_valid(c):
				c.rotation = sin(idle_time * 3.2 + i * 1.1) * 0.22 + (i - 1) * 0.28
				c.position.y = -absf(sin(idle_time * 3.2 + i * 1.1)) * 34.0
	if is_instance_valid(home) and home.is_inside_tree():
		home.tick(settings.values.reduced_motion)

var _watch := 0.0
var _repairs := 0
var _switch_seen := 0.0

## The table's interface must always be there when no menu is open: shown, complete, and the cards not stuck in a switch.
## Called twice a second and at the end of a theme switch. A switch that failed half way (a script error, a slow phone,
## the app sent to the background) leaves nothing behind that the player cannot fix: the HUD is built again and shown.
func check_interface(force := false) -> void:
	if not is_instance_valid(session) or busy or not routes.is_empty():
		_switch_seen = 0.0
		return
	var hud: Hud = session.hud
	var board: Board3D = session.board
	if board.switching:
		_switch_seen += 0.5
		if _switch_seen > 12.0:      # a switch takes 1.3 s: something stopped it
			push_warning("theme switch did not finish, finishing it")
			board.finish_switch()
			_switch_seen = 0.0
	else:
		_switch_seen = 0.0
	var broken := not hud.complete or not is_instance_valid(hud.ui) or not hud.btn_menu.is_inside_tree()
	if broken and _repairs < 5:
		_repairs += 1
		push_warning("interface incomplete, building it again (%d)" % _repairs)
		hud.rebuild(skin)
		session.apply_settings()
		session.ctl.refresh_after_switch()
	if not hud.visible:
		hud.visible = true
	session.fx.visible = not settings.values.reduced_motion
	if force and hud.complete:
		_repairs = 0

func go_back() -> void:
	exit_failed = false
	if is_instance_valid(names_sheet):
		names_sheet.back()
		return
	if busy or skin == null:
		return
	if routes.size() > 0 and routes.back() == "online" and is_instance_valid(online):
		online.back()
		return
	if routes.size() > 1:
		routes.pop_back()
		draw_screen()
	elif routes.is_empty():
		if is_instance_valid(session) and session.hud.close_auction_history():
			return      # system Back closes the list of all turns first and returns to the bid
		open_screen("pause")
	elif is_instance_valid(session):
		routes.clear()
		draw_screen()
	elif can_exit():
		open_screen("exit")      # back on the title asks once

## The Exit button and the "Exit the game?" question exist in the Android app only (a browser tab is closed by the browser).
func can_exit() -> bool:
	return OS.get_name() == "Android" or OS.get_cmdline_user_args().has("--exit-test")

## Leaves the app. Settings are written first; the saved match and the statistics are written whenever they change.
func exit_game() -> void:
	if not settings.store():          # the same save path for the button and for the question; if it fails the player decides
		storage_error = true
		exit_failed = true
		if routes.is_empty() or routes.back() != "exit":
			routes.append("exit")
		draw_screen()
		return
	get_tree().quit()

func open_screen(name: String) -> void:
	if busy:
		return
	if name == "lesson":
		lesson = Lesson.new()
		busy = true
		draw_screen()
		await prepare_faces()
		busy = false
	if name == "new":
		draft_theme = skin.id
		draft_rules = remembered_rules()
		draft_level = settings.values.level
		show_rules = false
	routes.append(name)
	draw_screen()

func _layout() -> void:
	if not is_instance_valid(layout):
		return
	var viewport := get_viewport().get_visible_rect().size
	var safe := Rect2(Vector2.ZERO, viewport)
	if OS.has_feature("mobile"):
		var area := DisplayServer.get_display_safe_area()
		var window_size := Vector2(get_window().size)
		if area.has_area() and window_size.x > 0 and window_size.y > 0:
			var ratio := viewport / window_size
			safe = Rect2(Vector2(area.position) * ratio, Vector2(area.size) * ratio).intersection(safe)
	var unit := viewport.y / 1080.0
	var width := minf(1600.0, safe.size.x / unit - 104.0)
	layout.scale = Vector2.ONE * unit
	layout.position = safe.position + Vector2((safe.size.x - width * unit) / 2.0, 40 * unit)
	layout.size = Vector2(width, safe.size.y / unit - 80.0)
	if is_instance_valid(backplate):
		backplate.position = layout.position - Vector2(34, 26) * unit
		backplate.size = (layout.size + Vector2(68, 52)) * unit

func draw_screen() -> void:
	if is_instance_valid(root):
		remove_child(root)
		root.queue_free()
	root = null
	layout = null
	first_focus = null
	idle_cards = null
	backplate = null
	loading_cards.clear()
	error_label = null
	get_tree().paused = is_instance_valid(session) and not session.online and (busy or not routes.is_empty())   # a table with other people never stops
	if is_instance_valid(session):
		session.hud.visible = routes.is_empty() and not busy    # the table's own panels stay out of the menus
		session.fx.visible = session.hud.visible and not settings.values.reduced_motion
	if routes.is_empty() and not busy:
		return

	var page: String = "loading" if busy else routes.back()
	root = Control.new()
	add_child(root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if page == "title":
		build_home()
		focus_screen.call_deferred()
		return
	if page == "names_table":
		# Player names opened from the table (a long press on a portrait): the table waits, paused, behind the sheet
		open_names.call_deferred()
		return

	if not is_instance_valid(session) or page == "loading":
		var image := style.picture(skin.backdrop, Vector2.ZERO, true)
		root.add_child(image)
		image.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var shade := ColorRect.new()
		shade.color = Color("#071315")
		shade.color.a = 0.24
		root.add_child(shade)
		shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var veil := ColorRect.new()
	veil.color = Color(skin.col("panel").darkened(0.7), 0.42)
	root.add_child(veil)
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	if page not in ["loading", "pause"]:
		backplate = Panel.new()
		backplate.add_theme_stylebox_override("panel", style.panel(Color(skin.col("panel").darkened(0.35), 0.74), Color(skin.col("acc"), 0.5), 30, 3))
		backplate.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(backplate)
	var frame := style.column(14)
	layout = frame
	root.add_child(frame)
	_layout()
	if page == "loading":
		# the theme's card back, three of them rocking while the cards are made ready
		var stage := Control.new()
		stage.size_flags_vertical = Control.SIZE_EXPAND_FILL
		stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
		frame.add_child(stage)
		var holder := Control.new()
		holder.set_anchors_preset(Control.PRESET_CENTER)
		holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
		stage.add_child(holder)
		for i in range(3):
			var back := style.picture(skin.back_tex, Vector2(190, 278))
			back.position = Vector2((i - 1) * 150 - 95, -139 - 60)
			back.pivot_offset = Vector2(95, 278)
			holder.add_child(back)
			loading_cards.append(back)
		var message := style.label("Preparing the cards…", 60, true)
		message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		message.position = Vector2(-400, 150)
		message.size = Vector2(800, 80)
		holder.add_child(message)
	else:
		var names := {"new": "New game", "pause": "Paused", "settings": "Settings",
			"theme": "Table theme", "lesson": "How to play", "stats": "Statistics", "replace": "Start over?",
			"leave": "Leave the table?", "exit": "Exit the game?"}
		var header := style.row()
		var title_text: String = online.title() if page == "online" and is_instance_valid(online) else String(names.get(page, page))
		var title := style.label(title_text, 76, true)
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.add_child(title)
		var back_text: String = online.back_label() if page == "online" and is_instance_valid(online) else ("Stay" if page in ["leave", "exit"] else ("Resume" if page == "pause" and is_instance_valid(session) and session.online else "Back"))
		var back_button := style.button(back_text, go_back)
		header.add_child(back_button)
		if page == "exit":
			first_focus = back_button      # "Exit the game?" opens with Stay focused
		frame.add_child(header)
		# The same page drawn again keeps its place (a lobby redraws when somebody joins); a new page or a new message starts at the top.
		var place := page + ((":" + str(online.page) + ":" + str(online.message)) if page == "online" and is_instance_valid(online) else "")
		scroll_to = scroller.scroll_vertical if place == scroll_place and is_instance_valid(scroller) else 0
		scroll_place = place
		var scroll := ScrollContainer.new()
		scroller = scroll
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		scroll.follow_focus = true
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		frame.add_child(scroll)
		TouchScroll.enable(scroll)
		var body := style.column(16)
		body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		scroll.add_child(body)
		match page:
			"new": build_new(body)
			"pause": build_pause(body)
			"settings": build_settings(body)
			"theme": build_themes(body)
			"lesson": lesson.build(body, style, lesson_next, go_back, layout.size.x - 70.0)
			"stats": build_stats(body)
			"replace": build_replace(body)
			"online": online.build(body)
			"leave": online.build_leave(body)
			"exit": build_exit(body)
	error_label = style.label("Could not write to storage. Changes may be lost when you exit.", 32)
	error_label.visible = storage_error
	frame.add_child(error_label)
	focus_screen.call_deferred()

var scroller: ScrollContainer
var scroll_place := ""
var scroll_to := 0

func focus_screen() -> void:
	if is_instance_valid(first_focus) and first_focus.is_inside_tree():
		first_focus.grab_focus()
	await get_tree().process_frame
	await get_tree().process_frame
	if is_instance_valid(scroller):      # taking the focus may have scrolled the page
		scroller.scroll_vertical = scroll_to

func add_button(parent: Control, name: String, action: Callable, primary := false) -> Button:
	var button := style.button(name, action, primary)
	parent.add_child(button)
	if first_focus == null:
		first_focus = button
	return button

## The home screen (design/direction_1_4.md): the table's own picture, a wash on the left, then HomeScreen in the safe rectangle.
func build_home() -> void:
	var vs := get_viewport().get_visible_rect().size
	var unit := vs.y / 1080.0
	var back := Backdrop.new()
	root.add_child(back)
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back.setup(skin, false)                  # the table's picture, bottom centred with the theme's zoom, no ambient effect on home
	var wash := Gradient.new()
	wash.offsets = PackedFloat32Array([0.0, 0.38, 0.74, 1.0])
	wash.colors = PackedColorArray([Color("#030912", 0.93), Color("#030912", 0.72), Color("#030912", 0.14), Color("#030912", 0.14)])
	var across := GradientTexture2D.new()
	across.gradient = wash
	across.fill_from = Vector2(0, 0)
	across.fill_to = Vector2(1, 0)
	across.width = 512
	across.height = 4
	var wash_rect := TextureRect.new()
	wash_rect.texture = across
	wash_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	wash_rect.stretch_mode = TextureRect.STRETCH_SCALE
	wash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(wash_rect)
	wash_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var foot := Gradient.new()
	foot.offsets = PackedFloat32Array([0.0, 670.0 / 1080.0, 1.0])
	foot.colors = PackedColorArray([Color("#02070D", 0.0), Color("#02070D", 0.0), Color("#02070D", 0.7)])
	var down := GradientTexture2D.new()
	down.gradient = foot
	down.fill_from = Vector2(0, 0)
	down.fill_to = Vector2(0, 1)
	down.width = 4
	down.height = 512
	var foot_rect := TextureRect.new()
	foot_rect.texture = down
	foot_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	foot_rect.stretch_mode = TextureRect.STRETCH_SCALE
	foot_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(foot_rect)
	foot_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var primary := {"id": "continue", "label": "Continue", "icon": "play"} if not saved.is_empty() else {"id": "new", "label": "New game", "icon": "play"}
	var friends := {"id": "friends", "label": "Play with friends", "icon": "friends"} if Gate.available() else {}
	var lower: Array = []
	if not saved.is_empty():
		lower.append({"id": "new", "label": "New game", "icon": "new"})
	lower.append({"id": "lesson", "label": "How to play", "icon": "lesson"})
	lower.append({"id": "stats", "label": "Statistics", "icon": "stats"})
	lower.append({"id": "settings", "label": "Settings", "icon": "settings"})
	if can_exit():
		lower.append({"id": "exit", "label": "Exit", "icon": "exit"})
	home = HomeScreen.new()
	root.add_child(home)
	home.setup(skin, SafeArea.rect(get_viewport(), get_window()), unit, primary, friends, lower, fan_faces(), storage_error)
	home.chosen.connect(home_chosen)
	error_label = home.error_label
	first_focus = home.buttons.get(home_return, home.primary)
	if not is_instance_valid(first_focus):
		first_focus = home.primary

## An entry of the home screen was activated. The entry is remembered: coming back to the home screen puts the focus on it again.
func home_chosen(id: String) -> void:
	home_return = id
	match id:
		"continue":
			start_saved()
		"new":
			open_screen("new")
		"friends":
			open_online()
		"exit":
			exit_game()
		_:
			open_screen(id)

## The nine of hearts and the jack of spades of the active theme for the fan on the home screen (baked faces, decoded once).
func fan_faces() -> Array:
	if fan_cache.has(skin.id):
		return fan_cache[skin.id]
	var out: Array = []
	for id in ["9h", "Js"]:
		var img: Image = FaceBank._decode(skin.dir + "faces/%s.face" % id)
		if img == null:
			out.append(null)
			continue
		img.convert(Image.FORMAT_RGB8)
		if GameTheme.low_memory():
			img.shrink_x2()
		img.generate_mipmaps()
		out.append(ImageTexture.create_from_image(img))
	fan_cache[skin.id] = out
	return out

func build_new(body: VBoxContainer) -> void:
	if not show_rules:
		var row := style.row(24)
		body.add_child(row)
		var levels := style.column()
		levels.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(style.block(levels))
		levels.get_parent().size_flags_horizontal = Control.SIZE_EXPAND_FILL
		levels.add_child(style.label("Difficulty", 45, true))
		var group := ButtonGroup.new()
		for i in range(LEVELS.size()):
			var button := add_button(levels, "%s  ·  %s" % [LEVELS[i], LEVEL_HELP[i]], func(): draft_level = i)
			button.alignment = HORIZONTAL_ALIGNMENT_LEFT
			button.toggle_mode = true
			button.button_group = group
			button.set_pressed_no_signal(i == draft_level)
			button.add_theme_font_size_override("font_size", 35)
			button.add_theme_stylebox_override("pressed", style.panel(skin.col("panel").lightened(0.13), skin.col("acc"), 20, 4))
		var themes := style.column()
		row.add_child(style.block(themes))
		themes.get_parent().size_flags_horizontal = Control.SIZE_EXPAND_FILL
		themes.add_child(style.label("Table theme", 45, true))
		var preview := preview_for(draft_theme, Vector2(420, 290))
		preview.clip_contents = true
		themes.add_child(preview)
		var selector := style.row()
		themes.add_child(selector)
		var theme_name := style.label(name_of(draft_theme), 39)
		theme_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		theme_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cycle := func(direction: int):
			var ids := metadata.keys()
			draft_theme = ids[posmod(ids.find(draft_theme) + direction, ids.size())]
			theme_name.text = name_of(draft_theme)
			preview.texture = table_texture(draft_theme)
		if metadata.size() > 1:
			add_button(selector, "‹", cycle.bind(-1)).accessibility_name = "Previous theme"
		selector.add_child(theme_name)
		if metadata.size() > 1:
			add_button(selector, "›", cycle.bind(1)).accessibility_name = "Next theme"

	var controls := style.row()
	body.add_child(controls)
	var names_button := add_button(controls, "Player names", open_names)
	names_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	names_button.accessibility_name = "Player names"
	var toggle := add_button(controls, "Hide house rules" if show_rules else "House rules", func():
		show_rules = not show_rules
		draw_screen())
	toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var start := add_button(controls, "Start game", func():
		if saved.is_empty():
			start_new()
		else:
			open_screen("replace"), true)
	start.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	if show_rules:
		first_focus = toggle
		var grid := GridContainer.new()
		grid.columns = 2
		grid.add_theme_constant_override("h_separation", 16)
		grid.add_theme_constant_override("v_separation", 12)
		body.add_child(grid)
		for key in HOUSE_RULES:
			grid.add_child(rule_cell(key, func(): return draft_rules, func(r: Dictionary): draft_rules = r))

## The stake choices of the Single hand rule, in the order of the control: off (0), 3 or 6 game points.
const SINGLE_CHOICES := [0, 3, 6]

## House rules with the stake of the single hand (6 unless the player chose 3): what New game and the lobby start from.
static func default_house_rules() -> Dictionary:
	var rules := TwentyNine.default_rules()
	rules["single_points"] = TwentyNine.DEFAULT_SINGLE_POINTS
	return rules

## 0 = single hand off, else its stake (a missing or odd value reads as the default 6).
static func single_choice(rules: Dictionary) -> int:
	if not bool(rules.get("single_hand", false)):
		return 0
	var points: Variant = rules.get("single_points", TwentyNine.DEFAULT_SINGLE_POINTS)
	return 3 if (points is int or points is float) and int(points) == 3 else 6

static func single_help(rules: Dictionary) -> String:
	var stake := single_choice(rules)
	if stake == 0:
		return "Off. When on, a player who thinks they can win all eight tricks alone may say so after the deal: the partner sits out and there is no trump. You choose the stake, 3 or 6 game points."
	return "After the deal a player may play alone, with no trump and the partner sitting out. Win all eight tricks and score %d game points; lose a single trick and lose %d." % [stake, stake]

## One house rule as a cell of a rules page (New game and the lobby): a switch, and for Single hand a choice of Off, 3 or 6 points.
## `get_rules` returns the rules now; `set_rules` receives the changed copy. `editable` false shows them without letting them change.
func rule_cell(key: String, get_rules: Callable, set_rules: Callable, editable := true) -> Control:
	var rule: Array = HOUSE_RULES[key]
	var contents := style.column(6)
	var hint := style.label(rule[1], 34)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	if key == "single_hand":
		var current: Dictionary = get_rules.call()
		hint.text = single_help(current)
		contents.add_child(style.label(rule[0], 40, true))
		var choices := style.row(10)
		var group := ButtonGroup.new()
		for stake: int in SINGLE_CHOICES:
			var label := "Off" if stake == 0 else "%d points" % stake
			var button := add_button(choices, label, Callable())
			button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			button.toggle_mode = true
			button.button_group = group
			button.disabled = not editable
			button.accessibility_name = "Single hand, " + label
			button.add_theme_stylebox_override("pressed", style.panel(skin.col("panel").lightened(0.13), skin.col("acc"), 20, 4))
			button.set_pressed_no_signal(stake == single_choice(current))
			button.pressed.connect(func():
				var changed: Dictionary = (get_rules.call() as Dictionary).duplicate()
				changed["single_hand"] = stake != 0
				if stake != 0:
					changed["single_points"] = stake
				elif not changed.has("single_points"):
					changed["single_points"] = TwentyNine.DEFAULT_SINGLE_POINTS
				set_rules.call(changed)
				hint.text = single_help(changed))
		contents.add_child(choices)
		contents.add_child(hint)
	else:
		var action := add_button(contents, "", Callable())
		action.alignment = HORIZONTAL_ALIGNMENT_LEFT
		action.disabled = not editable
		var show := func(): action.text = "%s  ·  %s" % [rule[0], "On" if (get_rules.call() as Dictionary).get(key, false) else "Off"]
		show.call()
		action.pressed.connect(func():
			var changed: Dictionary = (get_rules.call() as Dictionary).duplicate()
			changed[key] = not bool(changed.get(key, false))
			set_rules.call(changed)
			show.call())
		contents.add_child(hint)
	var cell := style.block(contents)
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return cell

func build_exit(body: VBoxContainer) -> void:
	if exit_failed:
		body.add_child(style.label("Your settings could not be saved.", 41))
		add_button(body, "Retry", exit_game, true)
		return
	body.add_child(style.label("Your match and your settings are saved.", 41))
	add_button(body, "Exit", exit_game, true)

func build_replace(body: VBoxContainer) -> void:
	body.add_child(style.label("Starting a new game replaces your saved match.", 41))
	add_button(body, "Replace saved match", start_new, true)

func build_pause(body: VBoxContainer) -> void:
	var menu := style.column(14)
	menu.custom_minimum_size.x = 620
	menu.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	body.add_child(style.block(menu))
	menu.get_parent().size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	if is_instance_valid(session):
		var detail := MatchDetail.new()
		detail.setup(skin, session.ctl.score, skin.body_font)
		menu.add_child(detail)
	add_button(menu, "Resume", go_back, true)
	add_button(menu, "Theme", open_screen.bind("theme"))
	add_button(menu, "Settings", open_screen.bind("settings"))
	add_button(menu, "How to play", open_screen.bind("lesson"))
	if is_instance_valid(session) and session.online:
		add_button(menu, "Leave the table", open_screen.bind("leave"))
	else:
		add_button(menu, "Leave to title", leave_table)

func build_settings(body: VBoxContainer) -> void:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 20)
	grid.add_theme_constant_override("v_separation", 20)
	body.add_child(grid)
	add_volume(grid, "Music volume", "music")
	add_volume(grid, "Effects volume", "effects")
	# a full-width row of 120 below the sound controls
	var names_row := style.button("Change player names", open_names)
	names_row.custom_minimum_size.y = 120
	names_row.alignment = HORIZONTAL_ALIGNMENT_LEFT
	names_row.accessibility_name = "Change player names"
	body.add_child(names_row)
	if first_focus == null:
		first_focus = names_row
	var grid2 := GridContainer.new()
	grid2.columns = 2
	grid2.add_theme_constant_override("h_separation", 20)
	grid2.add_theme_constant_override("v_separation", 20)
	body.add_child(grid2)
	grid = grid2
	add_setting(grid, "Speed", "speed", Settings.SPEEDS)
	add_setting(grid, "Larger card indices", "large_indices", ["Off", "On"])
	add_setting(grid, "Hand for table buttons", "left_buttons", ["Right", "Left"])
	add_setting(grid, "Reduced motion", "reduced_motion", ["Off", "On"])
	add_button(body, "Table theme", open_screen.bind("theme"))
	if Gate.available() and (load("res://online/reach.gd") as GDScript).call("available"):
		# what leaves the phone when playing over the internet (never shown in the browser: Gate is closed there)
		var sent := style.label("Over the internet your name and moves are sent encrypted; the relay sees only that a table exists, IP addresses, times and sizes.", 30)
		sent.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		sent.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body.add_child(sent)

## Offline tables only: the table is paused and Player names opens over it.
func open_table_names() -> void:
	if busy or not is_instance_valid(session) or session.online or not routes.is_empty():
		return
	routes.append("names_table")
	draw_screen()

func open_names() -> void:
	if is_instance_valid(names_sheet):
		return
	var sheet := NameSheetScript.new()
	names_sheet = sheet
	sheet.open(skin, style, settings.values.reduced_motion, root)
	sheet.closed.connect(func(saved: bool):
		if not routes.is_empty() and routes.back() == "names_table":
			routes.pop_back()
		if saved:
			persist_settings()
			if is_instance_valid(session):
				session.ctl.refresh_names()
			draw_screen())

func add_volume(grid: GridContainer, title: String, key: String) -> void:
	var col := style.column(4)
	var frame := style.block(col)
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(frame)
	col.add_child(style.label(title, 42, true))
	var controls := style.row(10)
	col.add_child(controls)
	var amount := style.label(volume_text(key), 38)
	amount.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	amount.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	amount.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var change := func(offset: float):
		settings.values[key] = clampf(snappedf(settings.values[key] + offset, 0.1), 0.0, 1.0)
		amount.text = volume_text(key)
		settings.apply_audio()
		persist_settings()
		if key == "effects":
			Audio.sfx("button")
	var down := add_button(controls, "−", change.bind(-0.1))
	down.custom_minimum_size.x = 120
	down.accessibility_name = "Lower " + title.to_lower()
	controls.add_child(amount)
	var up := add_button(controls, "+", change.bind(0.1))
	up.custom_minimum_size.x = 120
	up.accessibility_name = "Raise " + title.to_lower()

func volume_text(key: String) -> String:
	return "%d%%" % roundi(settings.values[key] * 100)

func add_setting(grid: GridContainer, title: String, key: String, values: Array) -> void:
	var col := style.column(4)
	var frame := style.block(col)
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(frame)
	col.add_child(style.label(title, 42, true))
	var button := add_button(col, values[int(settings.values[key])], Callable())
	button.accessibility_name = title + ", " + button.text
	button.pressed.connect(func():
		var index := (int(settings.values[key]) + 1) % values.size()
		settings.values[key] = index if key == "speed" else bool(index)
		persist_settings()
		if key == "large_indices" and is_instance_valid(session):
			busy = true
			draw_screen()
			await prepare_faces()
			busy = false
			session.apply_settings()
			draw_screen()
			return
		button.text = values[index]
		button.accessibility_name = title + ", " + button.text
		if is_instance_valid(session):
			session.apply_settings())

func build_themes(body: VBoxContainer) -> void:
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 20)
	grid.add_theme_constant_override("v_separation", 20)
	body.add_child(grid)
	for id: String in metadata:
		var contents := style.column(8)
		var frame := style.block(contents)
		frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(frame)
		var preview := preview_for(id, Vector2(440, 236))
		contents.add_child(preview)
		var selected: bool = id == skin.id
		var text := "%s  ·  In use" % name_of(id) if selected else name_of(id)
		add_button(contents, text, select_theme.bind(id), selected)

func name_of(id: String) -> String:
	return metadata[id].get("name", id.capitalize())

func table_texture(id: String) -> Texture2D:
	return load("res://themes/%s/%s" % [id, metadata[id].thumb])   # the thumbnail: always in the main pack

func preview_for(id: String, extent: Vector2) -> TextureRect:
	return style.picture(table_texture(id), extent, true)

func build_stats(body: VBoxContainer) -> void:
	var table := style.column(0)
	body.add_child(style.block(table))
	stats_row(table, ["Level", "Matches", "Hands", "Win rate", "Bids made", "Best bid"], true)
	for i in range(LEVELS.size()):
		var row: Dictionary = stats.totals.levels[i]
		var matches := int(row.get("matches", 0))
		var rate := "—" if matches == 0 else "%d%%" % roundi(100.0 * row.get("wins", 0) / matches)
		var best := str(int(row.best)) if row.has("best") else "—"
		stats_row(table, [LEVELS[i], str(matches), str(int(row.get("hands", 0))), rate,
			str(int(row.get("bids", 0))), best], false)

func stats_row(table: VBoxContainer, values: Array, heading: bool) -> void:
	var row := style.row(12)
	row.custom_minimum_size.y = 112 if heading else 128
	for i in values.size():
		var cell := style.label(values[i], 34 if heading else 43, heading)
		cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if i == 0 else HORIZONTAL_ALIGNMENT_CENTER
		cell.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.custom_minimum_size.x = 175
		row.add_child(cell)
	if not heading:
		var rule := ColorRect.new()
		rule.custom_minimum_size.y = 2
		rule.color = Color(skin.col("acc"), 0.26)
		table.add_child(rule)
	table.add_child(row)

func lesson_next() -> void:
	if lesson.index + 1 >= Lesson.STEPS.size():
		go_back()
	else:
		lesson.index += 1
		lesson.solved = false
		draw_screen()

func persist_settings() -> void:
	if not settings.store():
		report_storage_error()

func report_storage_error() -> void:
	storage_error = true
	if is_instance_valid(error_label):
		error_label.visible = true
	elif is_instance_valid(session):
		session.hud.show_toast("Could not save your progress.", 3.0)

func checkpoint(events: Array) -> void:
	var ctl := session.ctl
	var changed := stats.record(ctl.level, events)
	var endings := events.filter(func(e): return e.type in ["hand_end", "match_end"])
	saved = {
		"game": ctl.core.to_dict(), "level": ctl.level, "theme": skin.id, "rules": ctl.core.rules.duplicate(),
		"ai": {"seed": str(ctl.rng.seed), "state": str(ctl.rng.state)}, "ending": endings, "stats": stats.totals.duplicate(true),
	}
	if not Storage.store_match(saved):
		report_storage_error()
	if changed and not stats.store():
		report_storage_error()

func start_saved() -> void:
	await start_table(saved.theme, int(saved.level), saved.rules, saved)

## The house rules of the last game that was started from New game (a key that is missing or damaged keeps its default).
func remembered_rules() -> Dictionary:
	var rules := default_house_rules()
	var kept: Variant = settings.values.get("rules", {})
	if kept is Dictionary:
		for key in rules:
			if key == "single_points":
				var stake: Variant = kept.get(key)
				if (stake is int or stake is float) and int(stake) in [3, 6] and float(stake) == int(stake):
					rules[key] = int(stake)
			elif kept.get(key) is bool:
				rules[key] = kept[key]
	return rules

func start_new() -> void:
	settings.values.theme = draft_theme
	settings.values.level = draft_level
	settings.values.rules = draft_rules.duplicate()
	persist_settings()
	await start_table(draft_theme, draft_level, draft_rules)

func start_table(id: String, level: int, rules: Dictionary, snapshot := {}) -> void:
	var t0 := Time.get_ticks_msec()
	busy = true
	draw_screen()
	dispose_session()
	await get_tree().process_frame
	await load_skin(id)
	await prepare_faces()
	session = Session.new()
	get_parent().add_child(session)
	session.setup(skin, settings, checkpoint)
	session.ctl.level = level
	session.pause_requested.connect(open_screen.bind("pause"))
	session.names_requested.connect(open_table_names)
	session.theme_requested.connect(select_theme)
	session.done.connect(finish_match)
	session.speed_changed.connect(func():
		settings.values.speed = (settings.values.speed + 1) % Settings.SPEEDS.size()
		persist_settings()
		session.apply_settings())
	routes.clear()
	busy = false
	draw_screen()
	if OS.get_cmdline_user_args().has("--timing"):
		print("TIMING start_table ", id, " ", Time.get_ticks_msec() - t0, " ms")
	var args := OS.get_cmdline_user_args()
	var seed_index := args.find("--seed")
	var seed_ := int(args[seed_index + 1]) if seed_index >= 0 and args.size() > seed_index + 1 else randi()
	var active := session
	active.ctl.run(seed_, rules, snapshot, active.restore_table)

func select_theme(id: String) -> void:
	if skin.id == id:
		go_back()
		return
	if busy:
		return
	if is_instance_valid(session) and session.board.switching:      # the cards are still turning over: one switch at a time
		routes.clear()
		draw_screen()
		session.hud.show_toast("One moment…", 1.2)
		return
	var t0 := Time.get_ticks_msec()
	busy = true
	draw_screen()                      # the "loading" page; the table stays paused behind it
	var nt: GameTheme = await fetch_theme(id)
	if nt != null:
		await FaceBank.load_all(self, nt, settings.values.large_indices)
	busy = false
	if nt == null:
		draw_screen()
		return
	settings.values.theme = id
	persist_settings()
	nt.local_seat = skin.local_seat           # an online table keeps its seat and the people's names across the switch
	nt.human_names = skin.human_names
	adopt(nt, true)
	if is_instance_valid(session):
		if not saved.is_empty():
			saved.theme = id
			if not Storage.store_match(saved):
				report_storage_error()
		routes.clear()
		draw_screen()                  # unpauses the table
		if OS.get_cmdline_user_args().has("--timing"):
			print("TIMING switch_theme ", id, " ready after ", Time.get_ticks_msec() - t0, " ms")
		await session.switch_theme(nt)
		check_interface(true)          # whatever the switch left undone, the interface is complete again
	else:
		go_back()

func dispose_session() -> void:
	if is_instance_valid(session):
		session.queue_free()
		session = null
	if skin != null:
		skin.local_seat = 0
		skin.human_names = {}
	Engine.time_scale = 1.0

func leave_table() -> void:
	dispose_session()
	routes.assign(["title"])
	draw_screen()

# --- playing with friends (Android, and debug runs with --net-test): the code lives in online/, never in the web export ---

func open_online() -> void:
	if busy or not Gate.available():
		return
	if not is_instance_valid(online):
		online = (load("res://online/hub.gd") as GDScript).new()
		add_child(online)
		online.setup(self)
		online.closed.connect(func():
			routes.assign(["title"])
			draw_screen())
		online.table_ready.connect(start_online_table)
	online.page = "name" if String(settings.values.get("player_name", "")) == "" else "choice"
	online.message = ""
	routes.append("online")
	draw_screen()

func start_online_table(table, seat: int) -> void:
	if busy:
		return
	var t0 := Time.get_ticks_msec()
	busy = true
	draw_screen()
	dispose_session()
	await get_tree().process_frame
	await prepare_faces()
	skin.local_seat = seat
	skin.human_names = {}
	session = Session.new()
	get_parent().add_child(session)
	session.setup(skin, settings, Callable(), seat, load("res://online/net_controller.gd"))
	session.pause_requested.connect(open_screen.bind("pause"))
	session.theme_requested.connect(select_theme)
	session.speed_changed.connect(func():
		settings.values.speed = (settings.values.speed + 1) % Settings.SPEEDS.size()
		persist_settings()
		session.apply_settings())
	var ctl = session.ctl
	ctl.table_over.connect(func(choice: String): online.after_match(choice))
	routes.clear()
	busy = false
	draw_screen()
	if OS.get_cmdline_user_args().has("--timing"):
		print("TIMING start_online_table ", Time.get_ticks_msec() - t0, " ms")
	ctl.run_net(table)

func finish_match() -> void:
	if stats.store() and Storage.clear_match():
		saved = {}
	else:
		report_storage_error()
	dispose_session()
	routes.assign(["title"])
	open_screen("new")
