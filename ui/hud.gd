class_name Hud
extends Control
## Everything flat on top of the table: the points panels, seats, prompts, bubbles, result banner.
## 1.1: all of it is laid out in design units (design/direction_1_1.md: 1080 high, W wide, C = W / 2) inside `ui`, which is
## scaled by view height / 1080, so every size and position of the specification holds at 4:3, 16:9 and 21:9.
## The HUD only displays what the controller tells it and reports button presses. It keeps its own copy of what it
## shows, so rebuild(theme) (live theme switching) can redraw it all in the new design.

signal action_chosen(action: Dictionary)
signal peek_pressed
signal last_trick_pressed
signal speed_pressed
signal menu_pressed
signal continue_pressed
signal continue2_pressed
signal theme_chosen(id: String)
signal names_requested           # a long press on a portrait (offline tables only): Player names

const FIRST_STRIP := Vector2(342, 80)
const HAND_PANEL := Vector2(544, 292)
const SIDE_SHAPE := ["●", "◆"]

var gt: GameTheme
var board: Board3D
var ui: Control                # design root
var W := 1920.0                # design width of the safe rectangle
var hand_c: Control
var match_c: Control
var contract_c: Control
var last_c: Control
var result_c: Control
var seat_c := {}               # seat -> Control
var bubbles := {}
var turn_seat := -1
var prompt_panel: PanelContainer
var prompt_title: Label
var prompt_note: Label
var prompt_box: VBoxContainer
var toast: Label
var banner: PanelContainer
var banner_title: Label
var banner_sub: Label
var banner_sub2: Label
var banner_btn: Button
var banner_btn2: Button
var banner_detail: MatchDetail
var btn_peek: IconButton
var btn_last: IconButton
var btn_speed: IconButton
var btn_menu: IconButton
var btn_theme: IconButton
var last_trick_box: PanelContainer
var theme_box: PanelContainer
var badge: Control
var pulse := 0.0
var names_hold := false       # offline: a long press on a portrait opens "Player names"
var _holds := {}              # seat -> the press target over its portrait
var _hold_id := 0
var mirror_tools := false     # setting: the table buttons sit at the left (left-handed play)
var _flash_on := false
# remembered state, replayed by rebuild()
var _roles := {}              # seat -> role text
var _hand := {"mode": "none"}
var _contract := {"visible": false}
var _match := [0, 0]
var _last := {}               # {side, name_seat, text}: the compact last-trick line
var _result := {}             # the centred result of the trick being awarded
var _seat_state := {}         # seat -> {won, turn}
var _tint := {"side": -1, "k": 0.0}
var _header_msg := ""         # replaces "HAND POINTS" for a moment (marriage)
var _header_alpha := 1.0
var _badge := {"state": "none", "suit": "", "mode": ""}
var _prompt_args := {}
var _banner_args := {}        # the open banner (result of a hand or of the match), replayed by rebuild(); a flashed headline is never kept
var complete := false         # true once _build() reached its end: the shell checks it and builds again if a switch left the HUD half made
var _peek_visible := false
var _speed_level := 1
var _bid_values: Array = []
var _bid_idx := 0
var _bid_label: Label
var _last_open_t := 0.0
var aud: AuctionPanels         # the auction of 1.4: ledger, holder panel, decision bar, list of all turns (ui/auction_panels.gd)
var sgl: SinglePanels          # the single hand of 1.4: offer, announcement, the line of the player who sits out (ui/single_panels.gd)
var _solo_seat := -1           # the declarer of a single hand (a ring round the portrait, an inset rule on South's plate)
var _sits_clear := false       # the packet of the partner who left has gone: a North who sits out may take the role tab below the plate

func setup(t: GameTheme, b: Board3D) -> void:
	gt = t
	board = b
	aud = AuctionPanels.new(self)
	sgl = SinglePanels.new(self)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	_build()
	if not get_viewport().size_changed.is_connected(_layout):
		get_viewport().size_changed.connect(_layout)
	_layout()

func _build() -> void:
	complete = false
	ui = Control.new()
	ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.pivot_offset = Vector2.ZERO
	add_child(ui)
	seat_c.clear()
	bubbles.clear()
	hand_c = _canvas(_draw_hand)
	match_c = _canvas(_draw_match)
	contract_c = _canvas(_draw_contract)
	last_c = _canvas(_draw_last)
	last_c.gui_input.connect(func(e):
		if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and _last.size() > 0:
			last_trick_pressed.emit())
	result_c = _canvas(_draw_result)
	_build_badge()
	_build_seats()
	aud.build(ui)
	sgl.build(ui)
	_build_prompt()
	_build_toolbar()
	_build_banner()
	_build_theme_box()
	toast = _label("", 34, gt.col("fg"))
	toast.visible = false
	toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(toast)
	complete = true

## Live theme switch: throw the old widgets away and build them again in the new design.
func rebuild(t: GameTheme) -> void:
	gt = t
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_build()
	_apply_state()
	_layout()

func _apply_state() -> void:
	set_badge(_badge["state"], _badge["suit"], _badge["mode"], false)
	btn_peek.visible = _peek_visible
	btn_speed.set_level(_speed_level)
	if not _prompt_args.is_empty() and not _is_auction_prompt(_prompt_args["legal"]) and not _is_offer_prompt(_prompt_args["legal"]):
		show_actions(_prompt_args["legal"], _prompt_args["ctx"])
	if not _banner_args.is_empty():      # the result of a hand waits for its button: it must come back, or the game never goes on
		var b := _banner_args
		show_banner(b["title"], b["sub"], b["button"], b["detail"], b["second"], false, b.get("sizes", []))
	for c in [hand_c, match_c, contract_c, last_c, result_c] + seat_c.values():
		c.queue_redraw()

# --- small builders ---------------------------------------------------------------

func _ink() -> Color:
	var c: Color = gt.col("panel")
	return Color(c.r, c.g, c.b, 1.0)

func _canvas(draw_fn: Callable) -> Control:
	var c := Control.new()
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	c.draw.connect(draw_fn.bind(c))
	ui.add_child(c)
	return c

func _style(radius := 23, bg := Color.TRANSPARENT, border_w := 2) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	var base: Color = gt.col("panel") if bg == Color.TRANSPARENT else bg
	sb.bg_color = Color(base.r, base.g, base.b, 0.98)
	sb.border_color = gt.col("acc")
	sb.set_border_width_all(border_w)
	sb.set_corner_radius_all(radius)
	sb.shadow_color = Color(0.01, 0.02, 0.02, 0.47)
	sb.shadow_size = 14
	sb.shadow_offset = Vector2(0, 6)
	sb.content_margin_left = 22
	sb.content_margin_right = 22
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	return sb

func _label(text: String, size_px: int, col: Color, display := false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", gt.display_font if display else gt.body_font)
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

func _button(text: String, min_size := Vector2(150, 120), size_px := 34, accent := false) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(min_size.x, maxf(min_size.y, 120))
	b.add_theme_font_override("font", gt.body_font)
	b.add_theme_font_size_override("font_size", maxi(size_px, 30))
	b.add_theme_color_override("font_color", gt.col("fg"))
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_pressed_color", gt.col("acc"))
	b.add_theme_color_override("font_disabled_color", Color(gt.col("fg"), 0.4))
	var base: Color = gt.col("panel")
	base.a = 0.98
	for st in ["normal", "hover", "pressed", "disabled", "focus"]:
		var sb := StyleBoxFlat.new()
		sb.set_corner_radius_all(23)
		sb.border_color = gt.col("acc")
		sb.set_border_width_all(2)
		sb.bg_color = base
		if accent:
			sb.bg_color = gt.col("acc").darkened(0.6)
			sb.bg_color.a = 0.98
		if st == "hover":
			sb.bg_color = sb.bg_color.lightened(0.18)
		elif st == "pressed":
			sb.bg_color = sb.bg_color.lightened(0.32)
		elif st == "disabled":
			sb.bg_color = Color(base.r, base.g, base.b, 0.5)
			sb.border_color = Color(gt.col("acc"), 0.3)
		elif st == "focus":
			sb.bg_color = Color(0, 0, 0, 0)
			sb.set_border_width_all(0)
		sb.shadow_color = Color(0, 0, 0, 0.35)
		sb.shadow_size = 5
		sb.shadow_offset = Vector2(0, 3)
		sb.content_margin_left = 18
		sb.content_margin_right = 18
		b.add_theme_stylebox_override(st, sb)
	b.pressed.connect(func(): Audio.sfx("button"))
	return b

# --- drawing helpers (text, panels, team marks) ---------------------------------------

func _tw(font: Font, text: String, size_px: int) -> float:
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size_px).x

## Text with its vertical middle at y. align: -1 left, 0 centre, 1 right (x is then the left edge, centre or right edge).
## The text shrinks to fit `maxw` (never below 30) and is then ellipsized.
func _txt(ci: CanvasItem, text: String, x: float, y: float, size_px: int, col: Color, align := 0, maxw := 0.0) -> void:
	var font: Font = gt.body_font
	var s := size_px
	if maxw > 0.0:
		while s > 30 and _tw(font, text, s) > maxw:
			s -= 1
		if _tw(font, text, s) > maxw:
			while text.length() > 1 and _tw(font, text + "…", s) > maxw:
				text = text.substr(0, text.length() - 1)
			text += "…"
	var w := _tw(font, text, s)
	var left := x - (w * 0.5 if align == 0 else (w if align > 0 else 0.0))
	var base := y + (font.get_ascent(s) - font.get_descent(s)) * 0.5
	ci.draw_string(font, Vector2(left, base), text, HORIZONTAL_ALIGNMENT_LEFT, -1, s, col)

func _panel(ci: CanvasItem, r: Rect2, radius := 23.0, stroke := Color.TRANSPARENT, fill := Color.TRANSPARENT) -> void:
	var sb := _style(int(radius))
	if stroke != Color.TRANSPARENT:
		sb.border_color = stroke
	if fill != Color.TRANSPARENT:
		sb.bg_color = fill
	ci.draw_style_box(sb, r)

## Team mark: a disc for US, a square turned 45 degrees for THEM, drawn as shapes so it never depends on font coverage.
func _mark(ci: CanvasItem, side: int, c: Vector2, size_px: float, col := Color.TRANSPARENT) -> void:
	var k: Color = gt.side_color(side) if col == Color.TRANSPARENT else col
	if side == 0:
		ci.draw_circle(c, size_px * 0.5, k)
	else:
		var h := size_px * 0.5
		ci.draw_colored_polygon(PackedVector2Array([c + Vector2(0, -h * 1.2), c + Vector2(h * 1.2, 0), c + Vector2(0, h * 1.2), c + Vector2(-h * 1.2, 0)]), k)

func _fg() -> Color:
	return gt.col("fg")

# --- the points panels ----------------------------------------------------------------

## Model: {mode: none|first|bidding|hand, bid_side, target, total, taken:[a,b], tricks:[a,b], solo, trick_no, points:[a,b]}
func set_hand(d: Dictionary) -> void:
	_hand = d
	hand_c.visible = String(d.get("mode", "none")) in ["first", "hand"]      # while bidding the ledger stands in the same place
	hand_c.queue_redraw()
	contract_c.queue_redraw()

func hand_model() -> Dictionary:
	return _hand

## [goal, need text, state] per side, from the counting rules of the specification.
func columns() -> Array:
	var h := _hand
	var b: int = h.get("bid_side", 0)
	var d := 1 - b
	var solo: bool = h.get("solo", false)
	var taken: Array = h["tricks"] if solo else h["taken"]
	var goal := [0, 0]
	var total: int = int(h.get("total", 28))
	var target: int = int(h.get("target", 16))
	goal[b] = 8 if solo else target
	goal[d] = 1 if solo else total - target + 1
	var out := [{}, {}]
	var made: bool = taken[b] >= goal[b]
	var stopped: bool = taken[d] >= goal[d]
	for side in range(2):
		var o := {"goal": goal[side], "taken": taken[side], "goal_text": ("Target %d" if side == b else "Stop at %d") % goal[side]}
		var need: String = "Need %d" % maxi(0, goal[side] - taken[side])
		if made:
			need = "Made" if side == b else "Out of reach"
		elif stopped:
			need = "Stopped" if side == d else "Out of reach"
		o["need"] = need
		out[side] = o
	return out

func _draw_hand(c: Control) -> void:
	var m := String(_hand.get("mode", "none"))
	if m == "none":
		return
	var ink := _ink()
	var col_fg := _fg()
	if m == "first" or m == "bidding":
		_panel(c, Rect2(0, 0, FIRST_STRIP.x, FIRST_STRIP.y))
		_txt(c, String(_hand.get("strip", "First deal")), FIRST_STRIP.x * 0.5, 40, 40, col_fg)
		return
	_panel(c, Rect2(0, 0, HAND_PANEL.x, HAND_PANEL.y))
	var solo: bool = _hand.get("solo", false)
	var hc := Color(col_fg, _header_alpha)
	if _header_msg != "":
		_txt(c, _header_msg, 25, 37, 34, hc, -1)
	else:
		_txt(c, "TRICKS WON" if solo else "HAND POINTS", 25, 37, 32, Color(col_fg, 1.0), -1)
		_txt(c, "Trick %d / 8" % int(_hand.get("trick_no", 1)), 518, 37, 32, col_fg, 1)
	c.draw_rect(Rect2(24, 64, 496, 2), Color(1, 1, 1, 0.23))
	c.draw_rect(Rect2(271, 77, 2, 194), Color(1, 1, 1, 0.23))
	var cols := columns()
	for side in range(2):
		var x := 138.0 + side * 268.0
		var k: Color = gt.side_color(side)
		var o: Dictionary = cols[side]
		if _tint["side"] == side and float(_tint["k"]) > 0.0:
			var r := Rect2(x - 125, 71, 250, 212)
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(k, 0.18 * float(_tint["k"]))
			sb.set_corner_radius_all(15)
			c.draw_style_box(sb, r)
		_mark(c, side, Vector2(x - (62.0 if side == 1 else 39.0), 98), 21.0)
		_txt(c, "THEM" if side == 1 else "US", x + 14, 98, 34, k, 0)
		if solo and side == int(_hand.get("bid_side", 0)):
			# the solo side: completed wins in 86 with "/ 8" in 38 on the same baseline, the pair centred
			var fnt: Font = gt.body_font
			var w1 := _tw(fnt, str(o["taken"]), 86)
			var w2 := _tw(fnt, " / 8", 38)
			var x0 := x - (w1 + w2) * 0.5
			var base := 154.0 + (fnt.get_ascent(86) - fnt.get_descent(86)) * 0.5
			c.draw_string(fnt, Vector2(x0, base), str(o["taken"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 86, k)
			c.draw_string(fnt, Vector2(x0 + w1, base), " / 8", HORIZONTAL_ALIGNMENT_LEFT, -1, 38, k)
		else:
			_txt(c, str(o["taken"]), x, 154, 86, k, 0)
		_txt(c, o["goal_text"], x, 209, 34, col_fg, 0)
		_txt(c, o["need"], x, 256, 40, k, 0, 244.0)
	if solo:
		pass

func _draw_match(c: Control) -> void:
	_panel(c, Rect2(0, 0, 424, 72))
	var col_fg := _fg()
	_txt(c, "MATCH", 23, 37, 30, col_fg, -1)
	_txt(c, "Us " + _signed(_match[0]), 204, 37, 34, col_fg, 0)
	_txt(c, "Them " + _signed(_match[1]), 335, 37, 34, col_fg, 0)

static func _signed(v: int) -> String:
	return "+%d" % v if v > 0 else ("0" if v == 0 else "−%d" % absi(v))

func set_score(score: Array, _animate := true) -> void:
	_match = [int(score[0]), int(score[1])]
	match_c.queue_redraw()

func _draw_contract(c: Control) -> void:
	if not _contract.get("visible", false):
		return
	_panel(c, Rect2(0, 0, 424, 104))
	var col_fg := _fg()
	var solo: bool = _contract.get("solo", false)
	var nm := String(_contract.get("name", "You"))
	if solo:
		var ss: int = int(_contract.get("side", 0))
		_mark(c, ss, Vector2(33, 28), 20.0, gt.side_color(ss))
		_txt(c, "%s plays alone" % nm if nm != "You" else "You play alone", 56, 28, 36, col_fg, -1, 350.0)
		_txt(c, "No trump · %d game points" % int(_contract.get("stake", 6)), 23, 76, 32, col_fg, -1, 378.0)
		return
	var bid := int(_contract.get("bid", 0))
	var font: Font = gt.body_font
	var mult := int(_contract.get("mult", 1))
	if mult > 1:
		# doubled: the bid on top, who doubled and the new value below
		_txt(c, "You bid %d" % bid if nm == "You" else "%s bid %d" % [nm, bid], 23, 31, 34, col_fg, -1, 208.0)
		var by := String(_contract.get("doubler", ""))
		var line := ("Doubled ×2" if mult == 2 else "Redoubled ×4") + ((" by " + by) if by != "" and mult == 2 else "")
		_txt(c, line, 23, 74, 30, gt.col("acc"), -1, 378.0)
		if not _contract.get("hide_trump", false):
			_txt(c, "Trump", 274, 31, 30, col_fg, 0)
		return
	if nm != "You" and _tw(font, "%s bid %d" % [nm, bid], 36) > 208.0:
		_txt(c, nm, 23, 34, 32, col_fg, -1, 208.0)
		_txt(c, "bid %d" % bid, 23, 72, 32, col_fg, -1, 208.0)
	else:
		_txt(c, "You bid %d" % bid if nm == "You" else "%s bid %d" % [nm, bid], 23, 51, 36, col_fg, -1, 208.0)
	if not _contract.get("hide_trump", false):
		_txt(c, "Trump", 274, 52, 30, col_fg, 0)

func set_contract(d: Dictionary) -> void:
	_contract = d
	contract_c.queue_redraw()
	badge.visible = bool(d.get("visible", false)) and not d.get("hide_trump", false) and _badge["state"] != "none"
	last_c.queue_redraw()

func _draw_last(c: Control) -> void:
	if _last.is_empty() or not _result.is_empty():
		return
	_panel(c, Rect2(0, 9, 424, 72), 22.0, gt.side_color(int(_last["side"])))   # the control is 120 high: a 120 unit touch target
	var col: Color = gt.side_color(int(_last["side"]))
	_mark(c, int(_last["side"]), Vector2(30, 45), 22.0)
	_txt(c, "Last · " + String(_last["text"]), 224, 45, 32, col, 0, 355.0)

func set_last(d: Dictionary) -> void:
	_last = d
	last_c.mouse_filter = Control.MOUSE_FILTER_STOP if not d.is_empty() else Control.MOUSE_FILTER_IGNORE
	last_c.queue_redraw()

func _draw_result(c: Control) -> void:
	if _result.is_empty():
		return
	var side: int = _result["side"]
	var col: Color = gt.side_color(side)
	var a := float(_result.get("alpha", 1.0))
	c.modulate.a = a
	_panel(c, Rect2(0, 0, 652, 90), 42.0, col)
	_mark(c, side, Vector2(41, 45), 24.0)
	_txt(c, "THEM" if side == 1 else "US", 68, 46, 38, col, -1)
	_txt(c, String(_result["who"]), 331, 46, 42, _fg(), 0, 290.0)
	_txt(c, String(_result["pts"]), 620, 45, 43, col, 1, 128.0)

# --- award (trick win) -----------------------------------------------------------------

## Starts the award: the winning seat's ring and inverted plate, and the result in the middle.
func award_begin(seat: int, side: int, who: String, pts_text: String) -> void:
	_result = {"seat": seat, "side": side, "who": who, "pts": pts_text, "alpha": 0.0}
	for s in seat_c:
		_seat_state[s] = {"won": s == seat, "turn": false}
		seat_c[s].queue_redraw()
	last_c.queue_redraw()

func award_frame(ms: float, reduced: bool) -> void:
	if _result.is_empty():
		return
	_result["alpha"] = 1.0 if reduced else _smooth(ms / 90.0)
	result_c.queue_redraw()
	var tint := 0.0
	if not reduced:
		var u := clampf((ms - 740.0) / 390.0, 0.0, 1.0)
		tint = sin(PI * u)
	_tint = {"side": int(_result["side"]) if tint > 0.0 else -1, "k": tint}
	hand_c.queue_redraw()

func award_end() -> void:
	_result = {}
	_tint = {"side": -1, "k": 0.0}
	result_c.queue_redraw()
	result_c.modulate.a = 1.0
	for s in seat_c:
		_seat_state[s] = {"won": false, "turn": false}
		seat_c[s].queue_redraw()
	hand_c.queue_redraw()
	last_c.queue_redraw()

static func _smooth(x: float) -> float:
	var k := clampf(x, 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)

## For the moment of a marriage the hand header reads "Marriage   20 → 16".
func marriage_header(old_t: int, new_t: int, reduced: bool) -> void:
	_header_msg = "Marriage   %d → %d" % [old_t, new_t]
	_header_alpha = 0.0 if not reduced else 1.0
	hand_c.queue_redraw()
	var tw := create_tween()
	if not reduced:
		tw.tween_method(func(v: float):
			_header_alpha = v
			hand_c.queue_redraw(), 0.0, 1.0, 0.09)
	tw.tween_interval(0.82 if not reduced else 1.0)
	if not reduced:
		tw.tween_method(func(v: float):
			_header_alpha = v
			hand_c.queue_redraw(), 1.0, 0.0, 0.09)
	tw.tween_callback(func():
		_header_msg = ""
		_header_alpha = 1.0
		hand_c.queue_redraw())

# --- seats --------------------------------------------------------------------------

func seat_center(seat: int) -> Vector2:
	match board.rel_seat(seat):
		3:
			return Vector2(140, 451)
		2:
			return Vector2(W * 0.5, 88)
		1:
			return Vector2(W - 140.0, 451)
		_:
			return Vector2(W - 114.0 if mirror_tools else 114.0, 815)

func _build_seats() -> void:
	for seat in range(4):
		var root := Control.new()
		root.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.size = Vector2(300, 200)
		ui.add_child(root)
		seat_c[seat] = root
		root.draw.connect(_draw_seat.bind(root, seat))
		if board.rel_seat(seat) != 0:
			var hold := Control.new()          # the portrait: held for 0.6 s it opens Player names (only when names_hold)
			hold.position = Vector2(86, 36)
			hold.size = Vector2(128, 128)
			hold.mouse_filter = Control.MOUSE_FILTER_STOP if names_hold else Control.MOUSE_FILTER_IGNORE
			hold.gui_input.connect(_hold_input)
			hold.accessibility_name = "Player portrait. Hold to change the names."
			root.add_child(hold)
			_holds[seat] = hold
		if not _seat_state.has(seat):
			_seat_state[seat] = {"won": false, "turn": false}
		var bub := PanelContainer.new()
		bub.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var bs := _style(20, gt.col("paper"), 2)
		bs.content_margin_top = 6
		bs.content_margin_bottom = 8
		bub.add_theme_stylebox_override("panel", bs)
		var bl := _label("", 32, gt.col("black"), true)
		bub.add_child(bl)
		bub.visible = false
		ui.add_child(bub)
		bubbles[seat] = bub

func _draw_seat(c: Control, seat: int) -> void:
	var rel := board.rel_seat(seat)
	var side := rel % 2                      # 0 = US (the local seat and its partner), whatever the absolute seat
	var col: Color = gt.side_color(side)
	var st: Dictionary = _seat_state.get(seat, {})
	var won: bool = st.get("won", false)
	var turn: bool = st.get("turn", false)
	var ink := _ink()
	var cen := Vector2(150, 100)
	var fg := _fg()
	var py := cen.y + (72.0 if rel != 0 else 0.0)
	if rel != 0:
		var tex: Texture2D = gt.seat_portrait(rel)
		if seat == _solo_seat:
			c.draw_arc(cen, 74.0, 0, TAU, 72, col, 6.0, true)      # the player who declared the single hand
		if won or turn:
			c.draw_arc(cen, 70.5, 0, TAU, 72, col if won else Color(0.99, 0.96, 0.88), 9.0 if won else 4.0, true)
		c.draw_circle(cen, 64.0, gt.col("edge"))
		var pts := PackedVector2Array()
		var uvs := PackedVector2Array()
		for i in range(64):
			var a := TAU * i / 64.0
			pts.append(cen + Vector2(cos(a), sin(a)) * 56.0)
			uvs.append(Vector2(0.5, 0.5) + Vector2(cos(a), sin(a)) * 0.5 * (56.0 / 64.0))
		c.draw_colored_polygon(pts, ink)
		if tex != null:
			c.draw_polygon(pts, PackedColorArray([Color.WHITE]), uvs, tex)
	var kind := String(seat_kind.get(seat, ""))      # online play: "human" | "bot" | "away"
	if _timer_seat == seat and _timer_frac > 0.0:
		var tcol := Color(gt.col("acc"), 0.92)
		if rel != 0:
			c.draw_arc(cen, 79.0, -PI * 0.5, -PI * 0.5 + TAU * _timer_frac, 72, tcol, 6.0, true)
		else:
			c.draw_line(Vector2(cen.x - 83.0 + 166.0 * (1.0 - _timer_frac), py + 38.0), Vector2(cen.x + 83.0, py + 38.0), tcol, 6.0, true)
	var w := 246.0 if rel != 0 else 166.0
	var r := Rect2(cen.x - w * 0.5, py - 26, w, 52)
	var sb := StyleBoxFlat.new()
	sb.bg_color = col if won else ink
	sb.border_color = fg if (won or turn) else gt.col("edge")
	sb.set_border_width_all(4 if (won or turn) else 2)
	sb.set_corner_radius_all(25)
	c.draw_style_box(sb, r)
	if seat == _solo_seat and rel == 0:
		var inset := StyleBoxFlat.new()          # South declared: an inset rule on the plate instead of a ring
		inset.bg_color = Color(0, 0, 0, 0)
		inset.border_color = col
		inset.set_border_width_all(4)
		inset.set_corner_radius_all(20)
		c.draw_style_box(inset, r.grow(-5.0))
	if won:
		c.draw_circle(Vector2(r.position.x + 29, py), 15.0, ink)
	_mark(c, side, Vector2(r.position.x + 29, py), 18.0)
	_txt(c, board_name(seat), cen.x + 13, py, 34, ink if won else fg, 0, w - 62.0)
	if kind != "":
		_draw_kind(c, kind, Vector2(r.end.x - 4.0, r.position.y + 2.0) if rel != 0 else Vector2(r.end.x + 4.0, r.position.y - 4.0), ink, fg, col)
	# role tab
	var role := String(_roles.get(seat, ""))
	if role != "":
		var tw := _tw(gt.body_font, role, 30) + 30.0
		if _solo_seat >= 0:
			tw = maxf(tw, 150.0)          # during a single hand the tabs are 150 x 42
		var tr: Rect2
		var narrow := W * 0.5 + 287.0 > W - 460.0      # the tab beside North would meet the contract
		if rel == 0:
			tr = Rect2(cen.x - tw * 0.5, py - 26 - 8 - 42, tw, 42)
		elif rel == 2:
			if narrow and _solo_seat >= 0:
				if role == "Sits out" and _sits_clear:
					tr = Rect2(cen.x - 75.0, 213.0, 150.0, 42.0)      # below the plate, once the packet has gone
				else:
					role = ""      # an active North: "Solo" is in the contract and the plate stays clear; the announcement carries the role meanwhile
			else:
				tr = Rect2(cen.x + w * 0.5 + 14, py - 21, tw, 42)
		else:
			tr = Rect2(cen.x - tw * 0.5, py + 26 + 8, tw, 42)
		if role == "":
			return
		var tb := StyleBoxFlat.new()
		tb.bg_color = Color(ink, 0.98)
		tb.set_corner_radius_all(16)
		tb.border_color = Color(gt.col("edge"), 0.6)
		tb.set_border_width_all(1)
		c.draw_style_box(tb, tr)
		_txt(c, role, tr.position.x + tw * 0.5, tr.position.y + 21, 30, gt.col("acc"), 0)

## A small mark for a person or a bot (online play), on the corner of the plate.
func _draw_kind(c: CanvasItem, kind: String, at: Vector2, ink: Color, fg: Color, side_col: Color) -> void:
	var fill := Color(fg, 0.96) if kind != "away" else Color(fg, 0.55)
	c.draw_circle(at, 21.0, gt.col("edge"))
	c.draw_circle(at, 18.0, ink)
	if kind == "bot":
		var box := Rect2(at + Vector2(-9, -7), Vector2(18, 15))
		c.draw_rect(box, fill, false, 2.5)
		c.draw_circle(at + Vector2(-3.5, 0), 1.9, fill)
		c.draw_circle(at + Vector2(3.5, 0), 1.9, fill)
		c.draw_line(at + Vector2(0, -7), at + Vector2(0, -12), fill, 2.5)
		c.draw_circle(at + Vector2(0, -13), 2.0, fill)
	else:
		c.draw_circle(at + Vector2(0, -5.5), 5.2, fill)
		c.draw_arc(at + Vector2(0, 10.5), 9.5, PI * 1.12, PI * 1.88, 18, fill, 3.4, true)

## Online play: the people and bots at the table, and the calm turn timer (the last 15 seconds of a turn).
var seat_kind := {}
var _timer_seat := -1
var _timer_frac := 0.0

func set_names_hold(on: bool) -> void:
	names_hold = on
	for s in _holds:
		if is_instance_valid(_holds[s]):
			(_holds[s] as Control).mouse_filter = Control.MOUSE_FILTER_STOP if on else Control.MOUSE_FILTER_IGNORE

func _hold_input(e: InputEvent) -> void:
	if not (e is InputEventMouseButton) or e.button_index != MOUSE_BUTTON_LEFT:
		return
	_hold_id += 1
	if e.pressed:
		var id := _hold_id
		get_tree().create_timer(0.6).timeout.connect(func():
			if id == _hold_id and names_hold:
				names_requested.emit())

func set_seat_kinds(kinds: Dictionary) -> void:
	if kinds == seat_kind:
		return
	seat_kind = kinds.duplicate()
	for s in seat_c:
		seat_c[s].queue_redraw()

func set_timer(seat: int, frac: float) -> void:
	frac = snappedf(clampf(frac, 0.0, 1.0), 0.01)
	if seat == _timer_seat and is_equal_approx(frac, _timer_frac):
		return
	var old := _timer_seat
	_timer_seat = seat
	_timer_frac = frac
	for s in [old, seat]:
		if seat_c.has(s):
			seat_c[s].queue_redraw()

## The seat's display name, with its seat added when two names coincide or one equals "You".
func board_name(seat: int) -> String:
	return gt.seat_name(seat)

func set_plate(_seat: int, _text: String) -> void:
	for s in seat_c:
		seat_c[s].queue_redraw()

func refresh_names() -> void:
	for s in seat_c:
		seat_c[s].queue_redraw()
	contract_c.queue_redraw()
	last_c.queue_redraw()

func bubble(seat: int, text: String, life := 1.9) -> void:
	var b: PanelContainer = bubbles[seat]
	var l: Label = b.get_child(0)
	l.text = text
	b.visible = true
	b.modulate = Color.WHITE
	b.scale = Vector2(0.6, 0.6)
	b.reset_size()
	b.pivot_offset = b.size * 0.5
	_place_bubble(seat)
	var tw := b.create_tween()
	tw.tween_property(b, "scale", Vector2.ONE, 0.18).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.tween_interval(life * board.speed)
	tw.tween_property(b, "modulate:a", 0.0, 0.3)
	tw.tween_callback(func():
		if is_instance_valid(b):
			b.visible = false)

func hide_bubbles() -> void:
	for s in bubbles:
		bubbles[s].visible = false
		bubbles[s].modulate.a = 0.0

func _place_bubble(seat: int) -> void:
	var b: PanelContainer = bubbles[seat]
	b.reset_size()
	var cen := seat_center(seat)
	var rel := board.rel_seat(seat)
	var x := clampf(cen.x - b.size.x * 0.5, 8.0, W - b.size.x - 8.0)
	if rel == 0:
		b.position = Vector2(clampf(cen.x - b.size.x * 0.5, 8.0, W - b.size.x - 8.0), cen.y - 26 - 56 - b.size.y - 6)
	elif rel == 2:
		b.position = Vector2(x, cen.y + 72 + 26 + 10)
	else:
		b.position = Vector2(x, cen.y + 72 + 26 + 60)

func set_turn(seat: int) -> void:
	turn_seat = seat
	for s in seat_c:
		var st: Dictionary = _seat_state.get(s, {"won": false, "turn": false})
		var t: bool = s == seat
		if st.get("turn", false) != t:
			st["turn"] = t
			_seat_state[s] = st
			seat_c[s].queue_redraw()

func set_marker(seat: int, text: String) -> void:
	_roles[seat] = text
	if seat_c.has(seat):
		seat_c[seat].queue_redraw()

# --- the trump badge ---------------------------------------------------------------------

func _build_badge() -> void:
	badge = Control.new()
	badge.size = Vector2(120, 120)
	badge.mouse_filter = Control.MOUSE_FILTER_STOP
	badge.draw.connect(_draw_badge)
	badge.gui_input.connect(func(e):
		if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and _peek_visible:
			peek_pressed.emit())
	badge.visible = false
	ui.add_child(badge)

func set_badge(state: String, suit := "", mode := "", animate := true) -> void:
	_badge = {"state": state, "suit": suit, "mode": mode}
	badge.visible = state != "none" and bool(_contract.get("visible", false)) and not _contract.get("hide_trump", false)
	badge.queue_redraw()
	if state == "shown" and animate:
		badge.pivot_offset = badge.size * 0.5
		badge.scale = Vector2(1.3, 1.3)
		var tw := badge.create_tween()
		tw.tween_property(badge, "scale", Vector2.ONE, 0.3).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

func _draw_badge() -> void:
	var c := badge.size * 0.5
	var r := 37.0
	var state: String = _badge["state"]
	var ink := _ink()
	badge.draw_circle(c + Vector2(0, 3), r + 1, Color(0, 0, 0, 0.3))
	badge.draw_circle(c, r, Color("#fff5dc") if state == "shown" else ink)
	badge.draw_arc(c, r, 0, TAU, 48, gt.col("edge"), 3.0, true)
	var suit: String = _badge["suit"]
	var mode: String = _badge["mode"]
	if state == "hidden":
		var f: Font = gt.body_font
		badge.draw_string(f, c + Vector2(-14, 17), "?", HORIZONTAL_ALIGNMENT_CENTER, 28, 47, _fg())
		return
	var col: Color = gt.col("red") if (suit == "h" or suit == "d") else gt.col("black")
	if suit != "":
		var out := PackedVector2Array()
		var k := 44.0 / 100.0
		for p in SvgPath.suit_polygon(suit):
			out.append(c + (p - Vector2(50, 50)) * k)
		badge.draw_colored_polygon(out, col)
	elif mode == "joker":
		var pts := PackedVector2Array()
		for i in range(10):
			var rr := 25.0 if i % 2 == 0 else 11.0
			var a := -PI * 0.5 + TAU * i / 10.0
			pts.append(c + Vector2(cos(a), sin(a)) * rr)
		badge.draw_colored_polygon(pts, gt.col("gold"))
	elif mode == "reverse":
		for k2 in range(2):
			var sg := 1.0 if k2 == 0 else -1.0
			var b0 := c + Vector2(0, -9.0 * sg)
			badge.draw_line(b0 + Vector2(-15.0 * sg, 0), b0 + Vector2(11.0 * sg, 0), gt.col("black"), 4.0, true)
			badge.draw_colored_polygon(PackedVector2Array([b0 + Vector2(20.0 * sg, 0), b0 + Vector2(9.0 * sg, -8), b0 + Vector2(9.0 * sg, 8)]), gt.col("black"))

## Centre of the badge in view pixels (the board flies the indicator into it).
func badge_center() -> Vector2:
	return ui.position + (badge.position + badge.size * 0.5) * ui.scale.x

# --- prompt ------------------------------------------------------------------------------

func _build_prompt() -> void:
	prompt_panel = PanelContainer.new()
	prompt_panel.add_theme_stylebox_override("panel", _style(23))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	prompt_title = _label("", 36, gt.col("acc"), true)
	prompt_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(prompt_title)
	prompt_note = _label("", 32, gt.col("fg"))
	prompt_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	prompt_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	prompt_note.custom_minimum_size.x = 620
	prompt_note.visible = false
	v.add_child(prompt_note)
	prompt_box = VBoxContainer.new()
	prompt_box.add_theme_constant_override("separation", 8)
	prompt_box.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_child(prompt_box)
	prompt_panel.add_child(v)
	prompt_panel.visible = false
	ui.add_child(prompt_panel)

func hide_prompt() -> void:
	_prompt_args = {}
	prompt_panel.visible = false
	aud.clear_decision()
	sgl.clear_decision()

## The offer of a single hand (skip and single are legal together only there).
func _is_offer_prompt(legal: Array) -> bool:
	for a in legal:
		if a["type"] == "single":
			return true
	return false

## The offer going round (or {}): whose turn it is and the stake. The local player's own answer comes with show_actions.
func set_single_offer(model: Dictionary) -> void:
	sgl.set_offer(model)

func set_solo(declarer: int, sitting: int) -> void:
	_solo_seat = declarer
	_sits_clear = false
	sgl.set_sitting_out(sitting, declarer)
	for s in seat_c:
		seat_c[s].queue_redraw()

func set_sits_clear(v: bool) -> void:
	_sits_clear = v
	for s in seat_c:
		seat_c[s].queue_redraw()

## The turn of the local player in the auction (pass is only ever legal there).
func _is_auction_prompt(legal: Array) -> bool:
	for a in legal:
		if a["type"] == "pass":
			return true
	return false

## The public auction for the ledger and the centre panels ({} hides them). The controller owns the model.
func set_auction(model: Dictionary) -> void:
	aud.set_model(model)

## True when the list of all turns was open and is closed now (Android Back, Escape).
func close_auction_history() -> bool:
	return aud.close_history()

func _row() -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	h.alignment = BoxContainer.ALIGNMENT_CENTER
	return h

func show_actions(legal: Array, ctx: Dictionary) -> void:
	_prompt_args = {"legal": legal, "ctx": ctx}
	if _is_auction_prompt(legal) and aud.active():
		prompt_panel.visible = false
		aud.set_decision(legal, ctx)
		return
	if _is_offer_prompt(legal):
		prompt_panel.visible = false
		sgl.set_decision(legal, ctx)
		return
	if _flash_on:
		banner.visible = false
		_flash_on = false
	for c in prompt_box.get_children():
		prompt_box.remove_child(c)
		c.queue_free()
	var title := ""
	var note := ""
	var has := {}
	for a in legal:
		has[a["type"]] = true
	var centered := true
	if has.has("bid") or (has.has("pass") and not has.has("play")):
		title = "Your bid" if ctx.get("high", 0) == 0 else "Bid to beat %d" % ctx["high"]
	elif has.has("trump"):
		title = "Choose your trump (secret)"
	elif has.has("double") or has.has("redouble"):
		title = "Double?" if has.has("double") else "Redouble?"
		note = double_note(has.has("double"), ctx)
	else:
		title = "Your move"
		centered = false
	prompt_panel.set_meta("centered", centered)
	var n_btn := 0
	var row := _row()
	_bid_values = []
	var bid_actions := {}
	for a in legal:
		if a["type"] == "bid":
			_bid_values.append(int(a["value"]))
			bid_actions[int(a["value"])] = a
	if not _bid_values.is_empty():
		_bid_values.sort()
		_bid_idx = 0
		var chooser := _row()
		var minus := _button("−", Vector2(120, 120), 64)
		var plus := _button("+", Vector2(120, 120), 64)
		_bid_label = _label(str(_bid_values[0]), 96, gt.col("acc"))
		_bid_label.custom_minimum_size = Vector2(150, 0)
		_bid_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		minus.pressed.connect(func():
			_bid_idx = maxi(_bid_idx - 1, 0)
			_bid_label.text = str(_bid_values[_bid_idx]))
		plus.pressed.connect(func():
			_bid_idx = mini(_bid_idx + 1, _bid_values.size() - 1)
			_bid_label.text = str(_bid_values[_bid_idx]))
		chooser.add_child(minus)
		chooser.add_child(_bid_label)
		chooser.add_child(plus)
		prompt_box.add_child(chooser)
		var bid_btn := _button("Bid", Vector2(230, 120), 40, true)
		bid_btn.pressed.connect(func(): action_chosen.emit(bid_actions[_bid_values[_bid_idx]].duplicate()))
		row.add_child(bid_btn)
		n_btn += 1
	for a in legal:
		var b: Control = null
		match a["type"]:
			"bid":
				continue
			"pass":
				b = _button("Pass", Vector2(190, 120), 36)
			"trump":
				if a.get("mode", "suit") == "suit":
					b = SuitButton.new()
					b.setup_suit(gt, a["suit"], self)
				else:
					b = _button({"seventh": "Seventh card", "joker": "Joker: no trump", "reverse": "Reverse"}.get(String(a["mode"]), String(a["mode"])), Vector2(250, 120), 32)
			"double":
				b = _button("Double (x2)", Vector2(240, 120), 34, true)
			"redouble":
				b = _button("Redouble (x4)", Vector2(260, 120), 34, true)
			"skip":
				b = _button(("No double" if has.has("double") else ("No redouble" if has.has("redouble") else "No")) if not has.has("play") else "Not now", Vector2(190, 120), 34)
			"single":
				b = _button("Play alone", Vector2(220, 120), 32)
			"ask":
				b = _button("Ask for trump", Vector2(260, 120), 32, true)
			"marriage":
				b = _button("Declare marriage", Vector2(300, 120), 32, true)
			_:
				continue
		var act: Dictionary = a.duplicate()
		b.pressed.connect(func(): action_chosen.emit(act))
		row.add_child(b)
		n_btn += 1
	if row.get_child_count() > 0:
		prompt_box.add_child(row)
	if n_btn == 0:
		hide_prompt()
		return
	# many buttons (suit choice with modes): a second row
	if row.get_child_count() > 4:
		var row2 := _row()
		while row.get_child_count() > 4:
			var ch := row.get_child(row.get_child_count() - 1)
			row.remove_child(ch)
			row2.add_child(ch)
			row2.move_child(ch, 0)
		prompt_box.add_child(row2)
	prompt_title.text = title
	prompt_title.visible = centered
	prompt_note.text = note
	prompt_note.visible = note != ""
	prompt_panel.visible = true
	_layout()
	_layout.call_deferred()

## Who a seat is in a sentence: "you", or the name (the direction when two names coincide).
func who_is(seat: int, you := "you") -> String:
	if seat < 0:
		return "someone"
	return you if gt.rel(seat) == 0 else PlayerNames.short_label(seat, gt)

## The sentence under "Double?" / "Redouble?": who holds the bid, who doubled whom and what the hand is worth then.
func double_note(is_double: bool, ctx: Dictionary) -> String:
	var bid := int(ctx.get("bid", ctx.get("high", 0)))
	if is_double:
		return "%s holds the bid at %d. Doubling plays this hand for 2 game points." % [who_is(int(ctx.get("bidder", -1)), "You"), bid]
	return "%s doubled your bid of %d. Redoubling plays this hand for 4 game points." % [who_is(int(ctx.get("doubler", -1)), "You"), bid]

func show_toast(text: String, life := 2.2) -> void:
	toast.text = text
	toast.visible = true
	toast.modulate = Color.WHITE
	toast.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	toast.add_theme_constant_override("outline_size", 8)
	toast.add_theme_font_override("font", gt.body_font)
	toast.reset_size()
	toast.position = Vector2(W * 0.5 - toast.size.x * 0.5, 320)
	var tw := toast.create_tween()
	tw.tween_interval(life)
	tw.tween_property(toast, "modulate:a", 0.0, 0.35)
	tw.tween_callback(func():
		if is_instance_valid(toast):
			toast.visible = false)

# --- toolbar, last trick, theme chooser --------------------------------------------------

func _build_toolbar() -> void:
	btn_menu = IconButton.new()
	btn_menu.setup(gt, "menu")
	btn_menu.pressed.connect(func(): menu_pressed.emit())
	btn_theme = IconButton.new()
	btn_theme.setup(gt, "theme")
	btn_theme.pressed.connect(func():
		theme_box.visible = not theme_box.visible
		_layout())
	btn_speed = IconButton.new()
	btn_speed.setup(gt, "speed")
	btn_speed.set_level(_speed_level)
	btn_speed.pressed.connect(func(): speed_pressed.emit())
	btn_last = IconButton.new()
	btn_last.setup(gt, "last")
	btn_last.pressed.connect(func(): last_trick_pressed.emit())
	btn_peek = IconButton.new()
	btn_peek.setup(gt, "peek")
	btn_peek.pressed.connect(func(): peek_pressed.emit())
	btn_peek.visible = false
	for b in [btn_menu, btn_theme, btn_speed, btn_last, btn_peek]:
		ui.add_child(b)
	last_trick_box = PanelContainer.new()
	last_trick_box.add_theme_stylebox_override("panel", _style(23))
	last_trick_box.visible = false
	last_trick_box.mouse_filter = Control.MOUSE_FILTER_STOP
	last_trick_box.gui_input.connect(func(e):
		if e is InputEventMouseButton and e.pressed:
			last_trick_box.visible = false
			get_viewport().set_input_as_handled())
	ui.add_child(last_trick_box)

func set_speed_level(i: int) -> void:
	_speed_level = i
	btn_speed.set_level(i)

func set_peek_visible(v: bool) -> void:
	_peek_visible = v
	btn_peek.visible = v

## History: a centred sheet with the four cards of the last trick, the seat names and who took it. Closes on tap or after 4 s.
func show_last_trick(trick: Array, info: Dictionary = {}) -> void:
	if last_trick_box.visible:
		last_trick_box.visible = false
		return
	for c in last_trick_box.get_children():
		c.queue_free()
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	var head := _label("Last trick", 36, gt.col("acc"), true)
	head.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(head)
	if not info.is_empty():
		var side: int = info["side"]
		var line := _label("%s %s  ·  %s %s" % [SIDE_SHAPE[side], "THEM" if side == 1 else "US", info["who"], info["pts"]], 32, gt.side_color(side))
		line.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(line)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 14)
	for t in trick:
		var col := VBoxContainer.new()
		var tr := TextureRect.new()
		tr.texture = gt.faces.get(t["card"])
		tr.custom_minimum_size = Vector2(140, 205)
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(tr)
		var nm := _label(PlayerNames.fit(t["seat"], gt, gt.body_font, 30, 140.0), 30, gt.col("fg"))
		nm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(nm)
		h.add_child(col)
	v.add_child(h)
	last_trick_box.add_child(v)
	last_trick_box.visible = true
	last_trick_box.reset_size()
	_layout()
	_last_open_t = Time.get_ticks_msec()
	var stamp := _last_open_t
	var tw := last_trick_box.create_tween()
	tw.tween_interval(4.0)
	tw.tween_callback(func():
		if is_instance_valid(last_trick_box) and stamp == _last_open_t:
			last_trick_box.visible = false)

## Small chooser with the table pictures.
func _build_theme_box() -> void:
	theme_box = PanelContainer.new()
	theme_box.add_theme_stylebox_override("panel", _style(23))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	var t := _label("Table", 34, gt.col("acc"), true)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(t)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 14)
	for id in GameTheme.installed():
		var info := GameTheme.peek(id)
		var b := Button.new()
		b.custom_minimum_size = Vector2(250, 170)
		for st in ["normal", "hover", "pressed", "focus"]:
			var sb := StyleBoxFlat.new()
			sb.bg_color = Color(0, 0, 0, 0.25)
			sb.set_corner_radius_all(14)
			sb.border_color = gt.col("acc") if id == gt.id else Color(gt.col("fg"), 0.4)
			sb.set_border_width_all(5 if id == gt.id else 2)
			if st == "hover":
				sb.bg_color = Color(1, 1, 1, 0.12)
			if st == "focus":
				sb.bg_color = Color(0, 0, 0, 0)
			b.add_theme_stylebox_override(st, sb)
		var vb := VBoxContainer.new()
		vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vb.set_anchors_preset(Control.PRESET_FULL_RECT)
		vb.alignment = BoxContainer.ALIGNMENT_CENTER
		var tr := TextureRect.new()
		tr.texture = info["thumb_tex"]
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		tr.custom_minimum_size = Vector2(234, 108)
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vb.add_child(tr)
		var nl := _label(String(info["name"]), 30, gt.col("fg"))
		nl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		nl.clip_text = true
		vb.add_child(nl)
		b.add_child(vb)
		var tid: String = id
		b.pressed.connect(func():
			theme_box.visible = false
			if tid != gt.id:
				theme_chosen.emit(tid))
		h.add_child(b)
	v.add_child(h)
	theme_box.add_child(v)
	theme_box.visible = false
	ui.add_child(theme_box)

# --- banner (hand result, headlines) ----------------------------------------------------------

func _build_banner() -> void:
	banner = PanelContainer.new()
	banner.add_theme_stylebox_override("panel", _style(23, gt.col("panel"), 2))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	banner_title = _label("", 64, gt.col("acc"), true)
	banner_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner_sub = _label("", 32, gt.col("fg"))
	banner_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner_sub2 = _label("", 32, gt.col("fg"))
	banner_sub2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner_sub2.visible = false
	banner_btn = _button("Continue", Vector2(260, 120), 38, true)
	banner_btn.pressed.connect(func(): continue_pressed.emit())
	banner_btn2 = _button("Lobby", Vector2(260, 120), 38, false)
	banner_btn2.pressed.connect(func(): continue2_pressed.emit())
	banner_btn2.visible = false
	banner_detail = MatchDetail.new()
	v.add_child(banner_title)
	v.add_child(banner_sub)
	v.add_child(banner_sub2)
	v.add_child(banner_detail)
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", 16)
	buttons.add_child(banner_btn)
	buttons.add_child(banner_btn2)
	v.add_child(buttons)
	banner.add_child(v)
	banner.visible = false
	ui.add_child(banner)

func show_banner(title: String, sub: String, button := "Continue", detail := false, second := "", fade := true, sizes: Array = []) -> void:
	_flash_on = false
	_banner_args = {"title": title, "sub": sub, "button": button, "detail": detail, "second": second, "sizes": sizes}
	var lines := sub.split("\n", true, 1) if not sizes.is_empty() else PackedStringArray([sub])
	banner_title.add_theme_font_size_override("font_size", int(sizes[0]) if not sizes.is_empty() else 64)
	banner_sub.add_theme_font_size_override("font_size", int(sizes[1]) if not sizes.is_empty() else 32)
	banner_sub2.add_theme_font_size_override("font_size", int(sizes[2]) if not sizes.is_empty() else 32)
	banner_sub2.text = lines[1] if lines.size() > 1 else ""
	banner_sub2.visible = lines.size() > 1
	banner_btn2.visible = second != ""
	banner_btn2.text = second
	banner_detail.visible = detail
	if detail:
		banner_detail.setup(gt, _match, ui_label_font())
	banner_title.text = title
	banner_sub.text = lines[0]
	banner_sub.visible = sub != ""
	banner_btn.text = button
	banner_btn.visible = button != ""
	banner.visible = true
	banner.reset_size()
	banner.modulate.a = 0.0 if fade else 1.0
	_layout()
	if fade:
		var tw := banner.create_tween()
		tw.tween_property(banner, "modulate:a", 1.0, 0.25)

func ui_label_font() -> Font:
	return gt.body_font

## The controller calls this while it waits for the button of a result: a banner that is lost for any reason comes back.
func ensure_banner() -> void:
	if not complete or not is_instance_valid(banner):      # a half built HUD is the shell's to repair (check_interface), not ours
		return
	if not _banner_args.is_empty() and not banner.visible and not _flash_on:
		var b := _banner_args
		show_banner(b["title"], b["sub"], b["button"], b["detail"], b["second"], false, b.get("sizes", []))

## Same for the prompt of the human's own turn (bid, trump, double...).
func ensure_prompt() -> void:
	if not complete or not is_instance_valid(prompt_panel):
		return
	if _prompt_args.is_empty() or not visible:
		return
	if _is_offer_prompt(_prompt_args["legal"]):
		if sgl.decision.is_empty():
			show_actions(_prompt_args["legal"], _prompt_args["ctx"])
	elif _is_auction_prompt(_prompt_args["legal"]) and aud.active():
		if aud.decision.is_empty() or not aud.bar.visible:
			show_actions(_prompt_args["legal"], _prompt_args["ctx"])
	elif not prompt_panel.visible:
		show_actions(_prompt_args["legal"], _prompt_args["ctx"])

func hide_banner() -> void:
	_flash_on = false
	_banner_args = {}
	banner.visible = false

## A short headline high on the table; the bid prompt takes its place when it appears.
func flash_title(title: String, life := 1.5) -> void:
	show_banner(title, "", "")
	_banner_args = {}      # a headline fades by itself: never brought back by a theme switch
	_flash_on = true
	var tw := banner.create_tween()
	tw.tween_interval(life)
	tw.tween_property(banner, "modulate:a", 0.0, 0.3)
	tw.tween_callback(func():
		if _flash_on and is_instance_valid(banner):
			banner.visible = false
			_flash_on = false)

# --- layout -----------------------------------------------------------------------------------------

func _layout() -> void:
	if board == null or ui == null or hand_c == null:
		return
	var vs := board.view_size()
	size = vs
	var u := board.unit()
	var sr := board.safe_rect()
	W = sr.size.x / u
	ui.scale = Vector2(u, u)
	ui.position = sr.position
	ui.size = Vector2(W, 1080)
	var d := Vector2(W, 1080)
	hand_c.position = Vector2(24, 24)
	hand_c.size = HAND_PANEL
	hand_c.visible = String(_hand.get("mode", "none")) in ["first", "hand"]
	match_c.position = Vector2(W - 448, 24)
	match_c.size = Vector2(424, 72)
	contract_c.position = Vector2(W - 448, 114)
	contract_c.size = Vector2(424, 104)
	last_c.position = Vector2(W - 448, 226)
	last_c.size = Vector2(424, 120)
	result_c.position = Vector2(W * 0.5 - 326, 360)
	result_c.size = Vector2(652, 90)
	aud.layout(W)
	sgl.layout(W)
	badge.position = Vector2(W - 80 - 60, 166 - 60)
	board.badge_px = badge_center()
	board.badge_size = 74.0
	for seat in seat_c:
		seat_c[seat].position = seat_center(seat) - Vector2(150, 100)
		seat_c[seat].queue_redraw()
	# tools: two at the left (peek, last trick), three at the right; mirrored together for left-handed play
	var lx := 8.0
	var rx := W - 128.0
	if mirror_tools:
		lx = W - 128.0
		rx = 8.0
	btn_peek.position = Vector2(lx, 628)
	btn_last.position = Vector2(lx, 944)
	btn_menu.position = Vector2(rx, 694)
	btn_theme.position = Vector2(rx, 814)
	btn_speed.position = Vector2(rx, 934)
	last_trick_box.reset_size()
	last_trick_box.position = Vector2(W * 0.5 - last_trick_box.size.x * 0.5, 540 - last_trick_box.size.y * 0.5)
	_place_prompt(d)
	theme_box.reset_size()
	theme_box.position = Vector2(W * 0.5 - theme_box.size.x * 0.5, 540 - theme_box.size.y * 0.5)
	banner.reset_size()
	banner.position = Vector2(W * 0.5 - banner.size.x * 0.5, 324)
	for s in bubbles:
		if bubbles[s].visible:
			_place_bubble(s)
	for c in [hand_c, match_c, contract_c, last_c, result_c]:
		c.queue_redraw()

func _place_prompt(d: Vector2) -> void:
	prompt_box.reset_size()
	prompt_panel.reset_size()
	if prompt_panel.get_meta("centered", true):
		prompt_panel.position = Vector2(W * 0.5 - prompt_panel.size.x * 0.5, 540 - prompt_panel.size.y * 0.5)
	else:
		# in the middle of a trick: the one contextual action sits in the clear band of the result label
		prompt_panel.position = Vector2(W * 0.5 - prompt_panel.size.x * 0.5, 405 - prompt_panel.size.y * 0.5)

func _process(dt: float) -> void:
	pulse += dt
	if aud != null:
		aud.process_wash()
