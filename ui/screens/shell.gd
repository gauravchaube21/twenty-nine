extends CanvasLayer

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
	"single_hand": ["Single hand", "Play without a partner for 3 game points. You need all eight tricks."],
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
	if not loading_cards.is_empty():
		idle_time += delta
		for i in loading_cards.size():
			var c := loading_cards[i]
			if is_instance_valid(c):
				c.rotation = sin(idle_time * 3.2 + i * 1.1) * 0.22 + (i - 1) * 0.28
				c.position.y = -absf(sin(idle_time * 3.2 + i * 1.1)) * 34.0
	if is_instance_valid(idle_cards) and not settings.values.reduced_motion:
		idle_time += delta
		idle_cards.position.y = sin(idle_time * 0.7) * 10.0

func go_back() -> void:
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
		open_screen("pause")
	elif is_instance_valid(session):
		routes.clear()
		draw_screen()
	elif OS.get_name() == "Android":
		get_tree().quit()    # back on the title leaves the app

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
		draft_rules = TwentyNine.default_rules()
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
	veil.color = Color(skin.col("panel").darkened(0.7), 0.42 if page != "title" else 0.70)
	root.add_child(veil)
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if page == "title":
		var gradient := Gradient.new()
		gradient.colors = PackedColorArray([Color(skin.col("panel").darkened(0.7), 0.97), Color(skin.col("panel").darkened(0.65), 0.05)])
		var strip := GradientTexture2D.new()
		strip.gradient = gradient
		strip.fill_to = Vector2(0.85, 0)
		var fade := style.picture(strip, Vector2.ZERO, true)
		fade.stretch_mode = TextureRect.STRETCH_SCALE
		root.add_child(fade)
		fade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		veil.color.a = 0.22

	if page not in ["title", "loading", "pause"]:
		backplate = Panel.new()
		backplate.add_theme_stylebox_override("panel", style.panel(Color(skin.col("panel").darkened(0.35), 0.74), Color(skin.col("acc"), 0.5), 30, 3))
		backplate.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(backplate)
	var frame := style.column(14)
	layout = frame
	root.add_child(frame)
	_layout()
	if page == "title":
		build_title(frame)
	elif page == "loading":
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
			"leave": "Leave the table?"}
		var header := style.row()
		var title_text: String = online.title() if page == "online" and is_instance_valid(online) else String(names.get(page, page))
		var title := style.label(title_text, 76, true)
		title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.add_child(title)
		var back_text: String = online.back_label() if page == "online" and is_instance_valid(online) else ("Stay" if page == "leave" else ("Resume" if page == "pause" and is_instance_valid(session) and session.online else "Back"))
		header.add_child(style.button(back_text, go_back))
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

func build_title(frame: VBoxContainer) -> void:
	var row := style.row(24)
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	frame.add_child(row)
	var menu := style.column(14)
	menu.custom_minimum_size.x = 630
	menu.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(menu)
	menu.add_child(style.label("Twenty-Nine", 100, true))
	var subtitle := style.label("A trick-taking card game", 38)
	subtitle.add_theme_color_override("font_color", skin.col("fg"))
	menu.add_child(subtitle)
	var gap := Control.new()
	gap.custom_minimum_size.y = 14
	menu.add_child(gap)
	if not saved.is_empty():
		add_button(menu, "Continue", start_saved, true)
	add_button(menu, "New game", open_screen.bind("new"), saved.is_empty())
	add_button(menu, "How to play", open_screen.bind("lesson"))
	add_button(menu, "Statistics", open_screen.bind("stats"))
	add_button(menu, "Settings", open_screen.bind("settings"))
	if Gate.available():
		add_button(menu, "Play with friends", open_online)

	var art := Control.new()
	art.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(art)
	idle_cards = Control.new()
	idle_cards.mouse_filter = Control.MOUSE_FILTER_IGNORE
	art.add_child(idle_cards)
	idle_cards.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for i in range(3):
		var face := style.picture(skin.back_tex, Vector2(230, 336))
		idle_cards.add_child(face)
		face.set_anchors_preset(Control.PRESET_CENTER)
		var offset := Vector2((i - 1) * 125 - 115, -168 + abs(i - 1) * 23)
		face.set_offset(SIDE_LEFT, offset.x)
		face.set_offset(SIDE_TOP, offset.y)
		face.set_offset(SIDE_RIGHT, offset.x + 230)
		face.set_offset(SIDE_BOTTOM, offset.y + 336)
		face.pivot_offset = Vector2(115, 270)
		face.rotation_degrees = [-17, 0, 17][i]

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
			var rule: Array = HOUSE_RULES[key]
			var contents := style.column(2)
			var hint := style.label(rule[1], 34)
			hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			var action := add_button(contents, "", func(): draft_rules[key] = not draft_rules[key])
			action.alignment = HORIZONTAL_ALIGNMENT_LEFT
			action.text = "%s  ·  %s" % [rule[0], "On" if draft_rules[key] else "Off"]
			action.pressed.connect(func(): action.text = "%s  ·  %s" % [rule[0], "On" if draft_rules[key] else "Off"])
			contents.add_child(hint)
			var cell := style.block(contents)
			cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			grid.add_child(cell)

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
	var names_row := style.button("Player names", open_names)
	names_row.custom_minimum_size.y = 120
	names_row.alignment = HORIZONTAL_ALIGNMENT_LEFT
	names_row.accessibility_name = "Player names"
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

func open_names() -> void:
	if is_instance_valid(names_sheet):
		return
	var sheet := NameSheetScript.new()
	names_sheet = sheet
	sheet.open(skin, style, settings.values.reduced_motion, root)
	sheet.closed.connect(func(saved: bool):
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

func start_new() -> void:
	settings.values.theme = draft_theme
	settings.values.level = draft_level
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
