extends Node
## Entry point. Debug flags after "--": --autoplay (the human seat plays itself through the same handlers),
## --shots <dir>, --seed N, --fast, --hands N, --theme id, --level N, --log

var theme: GameTheme
var board: Board3D
var hud: Hud
var fx: Fx
var fx_back: Fx
var switching := false
var ctl: GameController

func _arg(name: String, default := "") -> String:
	var a := OS.get_cmdline_user_args()
	var i := a.find(name)
	if i >= 0 and i + 1 < a.size():
		return a[i + 1]
	return default

func _flag(name: String) -> bool:
	return OS.get_cmdline_user_args().has(name)

func _ready() -> void:
	# B3: normal launches open the title. Keep the table diagnostics entry point.
	const Screens = preload("res://ui/screens/shell.gd")
	if not (_flag("--autoplay") or _flag("--shots") or _flag("--hands")):
		var shell := Screens.new()
		add_child(shell)
		if _arg("--tour", "") != "":
			var tour: Node = (load("res://tools/tour.gd") as GDScript).new()
			add_child(tour)
			tour.run(shell, _arg("--tour"))
		if _arg("--switch-test", "") != "":      # debug (WP L3): theme switching in the middle of a game, tools/switch_test.gd
			var probe: Node = (load("res://tools/switch_test.gd") as GDScript).new()
			add_child(probe)
			probe.run(shell, _arg("--switch-test"))
		if _arg("--l4-check", "") != "":      # debug (WP L4): crafted auction and single-hand states, tools/l4_check.gd
			var l4: Node = (load("res://tools/l4_check.gd") as GDScript).new()
			add_child(l4)
			l4.run(shell, _arg("--l4-check"))
		if _arg("--part1-check", "") != "":      # debug (WP L3): Exit button, back question, remembered house rules, tools/part1_check.gd
			var check: Node = (load("res://tools/part1_check.gd") as GDScript).new()
			add_child(check)
			check.run(shell, _arg("--part1-check"))
		return
	var themes := Screens.theme_folders()
	if themes.is_empty():
		push_error("No installed table themes")
		return
	var theme_id := _arg("--theme", themes[0])
	if theme_id not in themes:
		theme_id = themes[0]
	# End B3
	if _arg("--names", "") != "":      # debug: --names West,North,East (blank keeps the table's name)
		var parts := _arg("--names").split(",")
		var d := {}
		for k in parts.size():
			if parts[k] != "":
				d[str(3 - k)] = parts[k]
		PlayerNames.load_from(d)
	theme = GameTheme.load_theme(theme_id, false)
	Audio.set_theme_id(theme_id)
	# loading cover while the 32 faces are drawn
	var cl := CanvasLayer.new()
	cl.layer = 50
	add_child(cl)
	var cover := ColorRect.new()
	cover.color = Color(0.03, 0.05, 0.06)
	cover.set_anchors_preset(Control.PRESET_FULL_RECT)
	cl.add_child(cover)
	var lbl := Label.new()
	lbl.text = "Dealing the cards…"
	lbl.add_theme_font_override("font", theme.display_font)
	lbl.add_theme_font_size_override("font_size", 56)
	lbl.add_theme_color_override("font_color", theme.col("acc"))
	lbl.set_anchors_preset(Control.PRESET_CENTER)
	lbl.position = Vector2(-300, -40)
	cover.add_child(lbl)
	await get_tree().process_frame
	await FaceBank.load_all(self, theme)
	board = Board3D.new()
	add_child(board)
	board.setup(theme)
	var ui := CanvasLayer.new()
	ui.layer = 10
	add_child(ui)
	hud = Hud.new()
	ui.add_child(hud)
	hud.setup(theme, board)
	var fl := CanvasLayer.new()
	fl.layer = 11
	add_child(fl)
	fx = Fx.new()
	fl.add_child(fx)
	fx.setup(theme)
	var fb := CanvasLayer.new()      # behind the 3D cards: reveal decoration frames the card, never covers it
	fb.layer = -2
	add_child(fb)
	fx_back = Fx.new()
	fb.add_child(fx_back)
	fx_back.setup(theme)
	ctl = GameController.new()
	add_child(ctl)
	ctl.setup(theme, board, hud, fx, fx_back)
	ctl.want = _arg("--want", "")
	ctl.stop_after_reveal = _flag("--stop-after-reveal")
	ctl.switch_cb = Callable(self, "switch_theme")
	ctl.autoplay = _flag("--autoplay")
	ctl.fast = _flag("--fast")
	ctl.log_events = _flag("--log")
	ctl.level = int(_arg("--level", "1"))
	ctl.max_hands = int(_arg("--hands", "1000"))
	ctl.shots_dir = _arg("--shots", "")
	ctl.seq_dir = _arg("--seq", "")
	ctl.seq_step = float(_arg("--seq-step", "100"))
	board.reduced = _flag("--reduced")
	if ctl.seq_dir != "":
		DirAccess.make_dir_recursive_absolute(ctl.seq_dir)
	if ctl.shots_dir != "":
		DirAccess.make_dir_recursive_absolute(ctl.shots_dir)
	hud.set_score([0, 0], false)
	cl.queue_free()
	if _flag("--fast"):
		board.speed = 0.2
	if _arg("--speed", "") != "":
		board.speed = float(_arg("--speed"))
	var rules: Dictionary = CoreLoader.default_rules()
	if _arg("--rules", "") == "all":
		for k in rules:
			rules[k] = true
	if _flag("--redeal-test"):      # debug: shows how a redeal looks, 12 s into the hand
		get_tree().create_timer(12.0).timeout.connect(func():
			await ctl._ev({"type": "redeal", "reason": "no_trumps"})
			await get_tree().create_timer(1.0).timeout
			await ctl._shot("redeal_test")
			get_tree().quit())
	if _flag("--grow-test"):        # debug: pretend the window grew past 2560 px and check the 4K table picture is swapped in
		get_tree().create_timer(6.0).timeout.connect(func():
			print("BACKDROP before ", theme.backdrop.get_size(), " wanted at 1920: ", GameTheme.backdrop_width(3840, 1920), " at 3000: ", GameTheme.backdrop_width(3840, 3000))
			await theme.reload_backdrop(self, GameTheme.backdrop_width(3840, 3000))
			board.backdrop.set_texture(theme.backdrop)
			print("BACKDROP after ", theme.backdrop.get_size())
			await get_tree().create_timer(0.5).timeout
			await ctl._shot("grown")
			get_tree().quit())
	if _flag("--taps"):
		_tap_loop()
	if _arg("--switch-to", "") != "":
		_one_switch(_arg("--switch-to"))
	if _flag("--chooser"):
		_show_chooser()
	if _arg("--cycle", "") != "":
		_cycle_themes(float(_arg("--cycle")))
	await ctl.run(int(_arg("--seed", str(Time.get_ticks_msec()))), rules)

## Debug: a tap on the table every 0.7 s, to prove that skipping never double-awards or hangs.
func _tap_loop() -> void:
	while true:
		await get_tree().create_timer(0.7).timeout
		board.background_tapped.emit()

var _probe := false
var _probe_max := 0.0
var _probe_n := 0
func _process(dt: float) -> void:
	if _probe:
		_probe_n += 1
		_probe_max = maxf(_probe_max, dt)

func _one_switch(id: String) -> void:
	await get_tree().create_timer(14.0).timeout
	_probe = true
	var t0 := Time.get_ticks_msec()
	await switch_theme(id)
	_probe = false
	print("SWITCH ", id, " took ", Time.get_ticks_msec() - t0, " ms, frames ", _probe_n, ", longest frame ", snappedf(_probe_max * 1000.0, 1.0), " ms")
	await ctl._shot("after_switch_" + id)
	get_tree().quit()

func _show_chooser() -> void:
	await get_tree().create_timer(9.0).timeout
	hud.theme_box.visible = true
	hud._layout()
	await ctl._shot("chooser")
	hud.theme_box.visible = false

var _cycle_ids := ["marble", "pearl", "limonaia", "nightmail", "kite", "veranda"]

## Debug: switch to the next theme every N seconds, to prove that switching works at any moment.
func _cycle_themes(every: float) -> void:
	var i := 0
	while true:
		await get_tree().create_timer(every).timeout
		var id: String = _cycle_ids[i % _cycle_ids.size()]
		i += 1
		print("CYCLE -> ", id, " tex_mem_mb ", Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0)
		await switch_theme(id)
		print("CYCLED ", id, " tex_mem_mb ", Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0)

## Live switch at any moment: load and draw the new theme first, then the cards turn over in a wave.
func switch_theme(id: String) -> void:
	if switching or board.switching or id == theme.id:
		return
	switching = true
	var m0 := Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0
	var nt := await GameTheme.load_async(self, id)
	await FaceBank.load_all(self, nt)
	await get_tree().process_frame
	print("THEME_MEM ", id, " loaded: +", snappedf(Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0 - m0, 0.1), " MB (before ", snappedf(m0, 0.1), ")")
	var old := theme
	theme = nt
	ctl.gt = nt
	Audio.set_theme_id(id)
	Audio.play_music(id)
	fx.setup(nt)
	fx_back.setup(nt)
	hud.rebuild(nt)
	ctl.refresh_after_switch()
	if ctl.shots_dir != "":
		get_tree().create_timer(0.5).timeout.connect(func(): ctl._shot("switching_" + id))
	await board.switch_theme(nt)
	ctl.refresh_after_switch()
	old = null
	switching = false
