class_name AuctionPanels
extends RefCounted
## The auction of 1.4 (design/direction_1_4.md, "Auction"): who holds the bid, what the next touch does.
## Four pieces, all in design units inside the HUD's `ui`: the ledger (upper left, what happened), the holder panel (centre, who and how
## much), the decision bar or the waiting panel (lower centre) and the list of all turns (replaces the two centre panels).
## The public model comes from the controller and is the same for local and online tables:
##   {log: [{seat, kind: "bid"|"pass", value, forced, matched}], first, dealer, holder, high, actor, local, award: {seat, value}|{}, passes_open}
## Everything that must survive a theme switch lives here (this object outlives the HUD's widgets); `build()` makes the widgets again.

const LEDGER := Rect2(24, 24, 536, 308)
const SIDE := ["us", "them"]

var hud: Hud
var model := {}                  # empty while there is no auction on the table
var decision := {}               # {legal, ctx} while the local player chooses
var history_open := false
var hist_scroll := 0.0
var choice_idx := 0
var choice_id := -1
var ledger: Control
var centre: Control
var wait: Control
var bar: Control
var hist: Control
var hist_scroll_box: ScrollContainer
var _wash_seat := -1
var _wash_start := 0
var _block_until := 0
var _bar_dirty := false
var _focus_kind := ""
var _history_closed_for_turn := false

func _init(h: Hud) -> void:
	hud = h

# --- model -------------------------------------------------------------------------------------

func active() -> bool:
	return not model.is_empty()

func set_model(m: Dictionary) -> void:
	var old_n: int = (model.get("log", []) as Array).size()
	var new_n: int = (m.get("log", []) as Array).size()
	if new_n > old_n and old_n >= 0 and not (m["log"] as Array).is_empty() and not hud.board.reduced:
		_wash_seat = int((m["log"] as Array).back()["seat"])
		_wash_start = Time.get_ticks_msec()
	elif new_n < old_n:
		_wash_seat = -1
	model = m
	if m.is_empty():
		history_open = false
		hist_scroll = 0.0
	refresh()

func set_decision(legal: Array, ctx: Dictionary) -> void:
	var id := int(ctx.get("decision_id", 0))
	if id != choice_id:
		choice_id = id
		choice_idx = 0                           # a new decision starts at the smallest legal amount
		if history_open:
			history_open = false                 # a turn of the local player closes the list; the closing touch is never passed on
			_block_until = Time.get_ticks_msec() + 450
	decision = {"legal": legal, "ctx": ctx}
	_bar_dirty = true
	refresh()

func clear_decision() -> void:
	decision = {}
	_bar_dirty = true
	refresh()

func close_history() -> bool:
	if not history_open:
		return false
	history_open = false
	refresh()
	return true

func toggle_history() -> void:
	if not active():
		return
	history_open = not history_open
	hist_scroll = -1.0                      # opens at the latest turn
	refresh()
	if history_open and hist_scroll_box != null:
		hud.get_tree().process_frame.connect(func(): _scroll_end(), CONNECT_ONE_SHOT)

func _scroll_end() -> void:
	if is_instance_valid(hist_scroll_box):
		hist_scroll_box.scroll_vertical = int(hist_scroll_box.get_v_scroll_bar().max_value)

# --- derived facts --------------------------------------------------------------------------------

func _local() -> int:
	return int(model.get("local", 0))

func rel(seat: int) -> int:
	return posmod(seat - _local(), 4)

func side_of(seat: int) -> int:
	return rel(seat) % 2

func _holder() -> int:
	return int(model.get("holder", -1))

func _legal_values() -> Array:
	var out: Array = []
	for a: Dictionary in decision.get("legal", []):
		if a["type"] == "bid":
			out.append(int(a["value"]))
	out.sort()
	return out

func _has_pass() -> bool:
	for a: Dictionary in decision.get("legal", []):
		if a["type"] == "pass":
			return true
	return false

func _acting_locally() -> bool:
	return not decision.is_empty() and (_has_pass() or not _legal_values().is_empty())

## Latest numbered action of every seat in ascending order, then the untouched seats in the original turn order.
func latest_rows() -> Array:
	var log: Array = model.get("log", [])
	var first := int(model.get("first", 0))
	var rows: Array = []
	for k in range(4):
		var seat := (first + k) % 4
		var found := -1
		for i in range(log.size()):
			if int(log[i]["seat"]) == seat:
				found = i
		rows.append({"seat": seat, "n": found + 1, "entry": log[found] if found >= 0 else {}, "order": k})
	rows.sort_custom(func(a, b):
		var an: int = a["n"] if a["n"] > 0 else 100 + int(a["order"])
		var bn: int = b["n"] if b["n"] > 0 else 100 + int(b["order"])
		return an < bn)
	return rows

func action_text(e: Dictionary) -> String:
	if e.is_empty():
		return "Not yet"
	if e["kind"] == "pass":
		return "Pass"
	if bool(e.get("forced", false)):
		return "Forced %d" % int(e["value"])
	if bool(e.get("matched", false)):
		return "Matched %d" % int(e["value"])
	return "Bid %d" % int(e["value"])

func _holder_log_index() -> int:
	var log: Array = model.get("log", [])
	var holder := _holder()
	var at := -1
	for i in range(log.size()):
		if log[i]["kind"] == "bid" and int(log[i]["seat"]) == holder:
			at = i
	return at

# --- widgets ------------------------------------------------------------------------------------------

func build(ui: Control) -> void:
	ledger = _canvas(ui, _draw_ledger)
	ledger.position = LEDGER.position
	ledger.size = LEDGER.size
	ledger.mouse_filter = Control.MOUSE_FILTER_STOP
	ledger.focus_mode = Control.FOCUS_ALL
	ledger.gui_input.connect(_on_ledger_input)
	ledger.add_theme_stylebox_override("focus", _focus_box())
	centre = _canvas(ui, _draw_centre)
	wait = _canvas(ui, _draw_wait)
	bar = Control.new()
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(bar)
	hist = Control.new()
	hist.mouse_filter = Control.MOUSE_FILTER_STOP
	hist.draw.connect(_draw_history_frame)
	ui.add_child(hist)
	_bar_dirty = true
	_hist_built = false
	refresh()

func _canvas(ui: Control, fn: Callable) -> Control:
	var c := Control.new()
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	c.draw.connect(fn.bind(c))
	ui.add_child(c)
	return c

func _focus_box() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.border_color = hud.gt.col("fg")
	sb.set_border_width_all(5)
	sb.set_corner_radius_all(27)
	sb.expand_margin_left = 4
	sb.expand_margin_right = 4
	sb.expand_margin_top = 4
	sb.expand_margin_bottom = 4
	return sb

func layout(W: float) -> void:
	if ledger == null or not is_instance_valid(ledger):
		return
	var c := W * 0.5
	centre.position = Vector2(c - 320, 372)
	centre.size = Vector2(640, 234)
	wait.position = Vector2(c - 320, 626)
	wait.size = Vector2(640, 136)
	bar.position = Vector2(c - 496, 626)
	bar.size = Vector2(992, 180)
	hist.position = Vector2(c - 320, 372)
	hist.size = Vector2(640, 436)
	refresh()

## Shows what the state calls for. Cheap: the bar is only made again when the decision or the chosen amount changed.
func refresh() -> void:
	if ledger == null or not is_instance_valid(ledger):
		return
	var on := active()
	ledger.visible = on
	var local_acts := on and _acting_locally()
	var show_hist := on and history_open
	centre.visible = on and not show_hist
	hist.visible = show_hist
	wait.visible = on and not show_hist and not local_acts
	bar.visible = on and not show_hist and local_acts
	for c in [ledger, centre, wait]:
		c.queue_redraw()
	if on:
		ledger.accessibility_name = _ledger_description()
		centre.accessibility_name = _centre_description()
	if show_hist:
		_build_history()
	if bar.visible and _bar_dirty:
		_bar_dirty = false
		_rebuild_bar()
	elif not bar.visible:
		_bar_dirty = true
		if bar.get_child_count() > 0:
			for ch in bar.get_children():
				bar.remove_child(ch)
				ch.queue_free()

func process_wash() -> void:
	if ledger != null and is_instance_valid(ledger) and ledger.visible and _wash_seat >= 0:
		if Time.get_ticks_msec() - _wash_start > 200:
			_wash_seat = -1
		ledger.queue_redraw()

# --- the ledger -----------------------------------------------------------------------------------------------

func _on_ledger_input(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT and not e.pressed:
		if Rect2(Vector2.ZERO, ledger.size).has_point(e.position):
			toggle_history()
			ledger.accept_event()
	elif e is InputEventKey and e.pressed and (e.keycode == KEY_ENTER or e.keycode == KEY_SPACE or e.keycode == KEY_KP_ENTER):
		toggle_history()
		ledger.accept_event()

func _txt(c: CanvasItem, text: String, x: float, y: float, size: int, col: Color, align := -1) -> float:
	var font: Font = hud.gt.body_font
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var left := x - (w * 0.5 if align == 0 else (w if align > 0 else 0.0))
	c.draw_string(font, Vector2(left, y + (font.get_ascent(size) - font.get_descent(size)) * 0.5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)
	return w

## The name of a seat (with its direction when it needs one) fitted into `width`, drawn from x. Returns the width used.
func _name(c: CanvasItem, seat: int, x: float, y: float, size: int, col: Color, width: float) -> float:
	var parts: Array = PlayerNames.fit_row(seat, hud.gt, hud.gt.body_font, size, width)
	var used: float = _txt(c, parts[0], x, y, parts[2], col)
	if parts[1] != "":
		used += _txt(c, parts[1], x + used, y, parts[2], col)
	return used

func _smooth(x: float) -> float:
	var k := clampf(x, 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)

func _draw_row(c: CanvasItem, x0: float, x1: float, cy: float, row: Dictionary, lead: bool, wash: float) -> void:
	var gt: GameTheme = hud.gt
	var fg: Color = gt.col("fg")
	var seat: int = row["seat"]
	var n: int = row["n"]
	var side := side_of(seat)
	var sc: Color = gt.side_color(side)
	var resting := Color(1, 1, 1, 0.09) if lead else Color(1, 1, 1, 0.0)
	var fill := resting
	if wash > 0.0:
		fill = Color(fg, 0.16).lerp(resting, _smooth(1.0 - wash))      # the changed row washes from 16% foreground to its resting fill
	if fill.a > 0.0:
		var sb := StyleBoxFlat.new()
		sb.bg_color = fill
		sb.set_corner_radius_all(12)
		c.draw_style_box(sb, Rect2(x0, cy - 28, x1 - x0, 56))
	var ink: Color = sc if lead else fg
	var played := n > 0
	var dim := 1.0 if played else 0.78
	var right := x1 - 8.0
	var action := action_text(row["entry"])
	var asz := 34 if played else 31
	var aw := hud.gt.body_font.get_string_size(action, HORIZONTAL_ALIGNMENT_LEFT, -1, asz).x
	_txt(c, str(n) if played else "–", x0 + 8.0, cy, 30, Color(ink, 0.8 if not lead else 1.0) if played else Color(fg, dim), -1)
	hud._mark(c, side, Vector2(x0 + 8.0 + 68.0, cy), 20.0)
	_name(c, seat, x0 + 8.0 + 92.0, cy, 34, ink if played else Color(fg, dim), maxf(right - aw - 16.0 - (x0 + 8.0 + 92.0), 60.0))
	_txt(c, action, right, cy, asz, ink if played else Color(fg, dim), 1)

func _draw_ledger(c: Control) -> void:
	if not active():
		return
	hud._panel(c, Rect2(0, 0, 536, 308))
	var fg: Color = hud.gt.col("fg")
	_txt(c, "Bidding", 28, 42, 36, fg, -1)
	_txt(c, "Back to bid" if history_open else "All turns ›", 508, 42, 31, hud.gt.side_color(0), 1)
	c.draw_rect(Rect2(20, 73, 496, 2), Color(1, 1, 1, 0.2))
	var lead_at := _holder_log_index()
	var rows := latest_rows()
	var wash := 0.0
	if _wash_seat >= 0:
		wash = 1.0 - clampf(float(Time.get_ticks_msec() - _wash_start) / 180.0, 0.0, 1.0)
	for k in range(rows.size()):
		var row: Dictionary = rows[k]
		var lead: bool = lead_at >= 0 and int(row["n"]) == lead_at + 1
		_draw_row(c, 20.0, 516.0, 102.0 + 56.0 * k, row, lead, wash if int(row["seat"]) == _wash_seat else 0.0)

func _ledger_description() -> String:
	var parts: Array[String] = ["Bidding. Touch to read every turn."]
	for row: Dictionary in latest_rows():
		var who := _spoken(int(row["seat"]))
		parts.append("%s: %s" % [who, action_text(row["entry"])])
	return " ".join(parts)

func _spoken(seat: int) -> String:
	var nm: String = hud.gt.seat_name(seat)
	var word := PlayerNames.unique_suffix(seat, hud.gt)
	return nm if word == "" else "%s, %s" % [nm, word]

# --- the holder panel ------------------------------------------------------------------------------------------

## The facts of the current moment for the centre panel and the buttons.
func situation() -> Dictionary:
	var holder := _holder()
	var high := int(model.get("high", 0))
	var empty := holder < 0
	var r := rel(holder) if not empty else -1
	var mine := r == 0
	var partner := r == 2
	var values := _legal_values()
	var acting := _acting_locally()
	var choice := -1
	if not values.is_empty():
		choice_idx = clampi(choice_idx, 0, values.size() - 1)
		choice = values[choice_idx]
	var match := (not empty) and choice == high
	var role := "BIDDING" if empty else ("US · You" if mine else ("US · Your partner" if partner else "THEM · Opponent"))
	var who := "No bids yet" if empty else ("You hold the bid" if mine else hud.gt.seat_name(holder))
	var label := ""
	if not empty and not mine:
		label = "your partner" if partner else PlayerNames.short_label(holder, hud.gt)
	var hint := ""
	var warn := false
	var verb := "Open bidding"
	var log: Array = model.get("log", [])
	var no_bid_passes := empty and log.size() == 3
	if acting:
		if values.is_empty():
			hint = "Only Pass is available."
		elif empty:
			hint = "Open at %d or pass." % values[0]
			if no_bid_passes:
				hint = "Pass sets the dealer to 16." if bool((model.get("rules", {}) as Dictionary).get("forced_dealer", false)) else "Pass to redeal."
		elif partner:
			hint = "Matching takes your partner’s bid." if match else "Pass to keep your partner in front."
			warn = true
		else:
			hint = ("Match to take the bid at %d." % high) if match else "Bid higher to take the lead."
		if not empty:
			verb = ("Match " if match else ("Raise " if partner else "Beat ")) + label
	elif empty:
		hint = "Waiting for the next turn."
	else:
		hint = "You wait while the others decide." if mine else "Waiting for the next turn."
	return {"empty": empty, "holder": holder, "high": high, "mine": mine, "partner": partner, "role": role, "who": who, "hint": hint,
		"warn": warn and acting, "verb": verb, "choice": choice, "values": values, "acting": acting, "match": match,
		"minimum": (values[0] if not values.is_empty() else 16)}

func _draw_centre(c: Control) -> void:
	if not active() or history_open:
		return
	var gt: GameTheme = hud.gt
	var s := situation()
	var fg: Color = gt.col("fg")
	var holder: int = s["holder"]
	var side := 0 if s["empty"] else side_of(holder)
	var sc: Color = gt.side_color(side)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(hud._ink(), 1.0)
	sb.border_color = sc if not s["empty"] else gt.col("edge")
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 8)
	c.draw_style_box(sb, Rect2(0, 0, 640, 234))
	# who
	var x := 28.0
	if not s["empty"]:
		hud._mark(c, side, Vector2(x + 12.0, 46), 20.0, sc)
		x += 38.0
	_txt(c, s["role"], x, 46, 34, sc if not s["empty"] else fg, -1)
	if s["empty"] or s["mine"]:
		_txt(c, s["who"], 28, 102, 54, fg, -1)
	else:
		var parts: Array = PlayerNames.fit_row(holder, gt, gt.body_font, 54, 406.0)
		var used: float = _txt(c, parts[0], 28, 102, parts[2], fg, -1)
		if parts[1] != "":
			_txt(c, parts[1], 28 + used, 102, parts[2], fg, -1)
	# how much
	_txt(c, "MINIMUM" if s["empty"] else "HIGH BID", 530, 38, 30, fg, 0)
	_txt(c, str(s["minimum"] if s["empty"] else s["high"]), 530, 97, 88, sc if not s["empty"] else fg, 0)
	c.draw_rect(Rect2(28, 155, 584, 2), Color(1, 1, 1, 0.2))
	# the line
	var acc: Color = gt.col("acc")
	var hint: String = s["hint"]
	var hf: Font = gt.body_font
	var hw := hf.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 33).x
	if s["warn"]:
		var total := 33.0 + 12.0 + hw
		var x0 := 320.0 - total * 0.5
		c.draw_arc(Vector2(x0 + 16.5, 194), 15.5, 0, TAU, 40, acc, 2.5, true)
		c.draw_circle(Vector2(x0 + 16.5, 186.0), 2.2, acc)
		c.draw_line(Vector2(x0 + 16.5, 192.0), Vector2(x0 + 16.5, 203.0), acc, 3.0, true)
		_txt(c, hint, x0 + 45.0, 194, 33, acc, -1)
	else:
		_txt(c, hint, 320, 194, 33, fg, 0)

func _centre_description() -> String:
	var s := situation()
	if s["empty"]:
		return "No bids yet. Minimum %d. %s" % [int(s["minimum"]), s["hint"]]
	var role: String = s["role"].replace(" · ", ", ")
	return "%s holds the bid at %d. %s. %s" % [s["who"] if not s["mine"] else "You", int(s["high"]), role, s["hint"]]

# --- waiting, award ---------------------------------------------------------------------------------------------

func _draw_wait(c: Control) -> void:
	if not active() or history_open or _acting_locally():
		return
	var gt: GameTheme = hud.gt
	var award: Dictionary = model.get("award", {})
	var seat := int(award.get("seat", model.get("actor", -1)))
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(hud._ink(), 1.0)
	sb.border_color = gt.col("edge")
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 8)
	c.draw_style_box(sb, Rect2(0, 0, 640, 136))
	if seat < 0:
		return
	var side := side_of(seat)
	var sc: Color = gt.side_color(side)
	var fg: Color = gt.col("fg")
	var font: Font = gt.body_font
	var mine := seat == _local()
	var tail := ""
	if not award.is_empty():
		tail = " win the bid" if mine else " wins the bid"
	else:
		tail = " to bid" if not mine else ""
	if mine:
		var text := "You" + (tail if not award.is_empty() else " to bid")
		var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 40).x
		var x0 := 320.0 - (w + 42.0) * 0.5
		hud._mark(c, side, Vector2(x0 + 10.0, 68), 20.0, sc)
		_txt(c, text, x0 + 42.0, 68, 40, fg, -1)
		return
	var tw := font.get_string_size(tail, HORIZONTAL_ALIGNMENT_LEFT, -1, 40).x
	var avail := 640.0 - 80.0 - 42.0 - tw
	var parts: Array = PlayerNames.fit_row(seat, gt, font, 40, avail)
	var nw := font.get_string_size(parts[0] + parts[1], HORIZONTAL_ALIGNMENT_LEFT, -1, int(parts[2])).x
	var total := 42.0 + nw + tw
	var x1 := 320.0 - total * 0.5
	hud._mark(c, side, Vector2(x1 + 10.0, 68), 20.0, sc)
	var used: float = _txt(c, parts[0], x1 + 42.0, 68, int(parts[2]), fg, -1)
	if parts[1] != "":
		used += _txt(c, parts[1], x1 + 42.0 + used, 68, int(parts[2]), fg, -1)
	_txt(c, tail, x1 + 42.0 + used, 68, 40, fg, -1)

# --- all turns ---------------------------------------------------------------------------------------------------

var _hist_built := false

func _draw_history_frame() -> void:
	if not is_instance_valid(hist):
		return
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(hud._ink(), 1.0)
	sb.border_color = hud.gt.col("edge")
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 8)
	hist.draw_style_box(sb, Rect2(0, 0, 640, 436))
	_txt(hist, "All turns", 24, 72, 36, hud.gt.col("fg"), -1)
	hist.draw_rect(Rect2(24, 130, 592, 2), Color(1, 1, 1, 0.2))

func _build_history() -> void:
	for ch in hist.get_children():
		hist.remove_child(ch)
		ch.queue_free()
	hist.queue_redraw()
	var back := Button.new()
	back.flat = true
	back.text = "Back"
	back.position = Vector2(480, 12)
	back.size = Vector2(136, 120)
	back.add_theme_font_override("font", hud.gt.body_font)
	back.add_theme_font_size_override("font_size", 36)
	for k in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		back.add_theme_color_override(k, hud.gt.side_color(0))
	back.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var empty := StyleBoxEmpty.new()
	for st in ["normal", "hover", "pressed", "focus", "disabled"]:
		back.add_theme_stylebox_override(st, empty)
	back.add_theme_stylebox_override("focus", _focus_box())
	back.accessibility_name = "Back to bid"
	back.pressed.connect(func(): close_history())
	hist.add_child(back)
	var sc := ScrollContainer.new()
	sc.position = Vector2(24, 132)
	sc.size = Vector2(592, 292)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	sc.mouse_filter = Control.MOUSE_FILTER_STOP
	hist.add_child(sc)
	preload("res://ui/screens/touch_scroll.gd").enable(sc)
	hist_scroll_box = sc
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 0)
	list.custom_minimum_size.x = 580
	sc.add_child(list)
	var log: Array = model.get("log", [])
	var lead_at := _holder_log_index()
	if log.is_empty():
		var row := Control.new()
		row.custom_minimum_size = Vector2(580, 56)
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.draw.connect(func(): _txt(row, "No bids yet", 8, 28, 34, hud.gt.col("fg"), -1))
		list.add_child(row)
	for i in range(log.size()):
		var entry: Dictionary = log[i]
		var row := Control.new()
		row.custom_minimum_size = Vector2(580, 56)
		row.mouse_filter = Control.MOUSE_FILTER_PASS
		var data := {"seat": int(entry["seat"]), "n": i + 1, "entry": entry}
		var is_lead := i == lead_at
		row.draw.connect(func(): _draw_row(row, 0.0, 580.0, 28.0, data, is_lead, 0.0))
		row.accessibility_name = "%d. %s, %s" % [i + 1, _spoken(int(entry["seat"])), action_text(entry)]
		list.add_child(row)
	# keep the place: a list that is already open keeps its scroll, a new one opens at the latest turn (and follows the end only there)
	var keep := hist_scroll
	var was_end := keep < 0.0
	hud.get_tree().process_frame.connect(func():
		if not is_instance_valid(sc):
			return
		var maxv := sc.get_v_scroll_bar().max_value - sc.get_v_scroll_bar().page
		sc.scroll_vertical = int(maxv) if was_end else int(keep), CONNECT_ONE_SHOT)
	sc.get_v_scroll_bar().value_changed.connect(func(v: float):
		var bar_ := sc.get_v_scroll_bar()
		hist_scroll = -1.0 if v >= bar_.max_value - bar_.page - 1.0 else v)

# --- the decision bar -------------------------------------------------------------------------------------------

func _solid_style(col: Color, edge: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.border_color = edge
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	return sb

func _make_button(rect: Rect2, solid: bool, border: Color = Color.TRANSPARENT) -> Button:
	var gt: GameTheme = hud.gt
	var ink := Color(hud._ink(), 1.0)
	var us: Color = gt.side_color(0)
	var b := Button.new()
	b.position = rect.position
	b.size = rect.size
	b.custom_minimum_size = rect.size
	b.focus_mode = Control.FOCUS_ALL
	var fill := us if solid else ink
	var edge := us if solid else (border if border != Color.TRANSPARENT else Color(gt.col("fg"), 0.35))
	b.add_theme_stylebox_override("normal", _solid_style(fill, edge))
	b.add_theme_stylebox_override("hover", _solid_style(fill, edge))
	b.add_theme_stylebox_override("pressed", _solid_style(Color(fill.r * 0.81, fill.g * 0.81, fill.b * 0.81, 1.0), edge))
	b.add_theme_stylebox_override("disabled", _solid_style(fill, edge))
	b.add_theme_stylebox_override("focus", _focus_box())
	var txt: Color = ink if solid else gt.col("fg")
	for k in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_disabled_color"]:
		b.add_theme_color_override(k, txt)
	b.add_theme_font_override("font", gt.body_font)
	return b

func _rebuild_bar() -> void:
	for ch in bar.get_children():
		bar.remove_child(ch)
		ch.queue_free()
	var gt: GameTheme = hud.gt
	var s := situation()
	var panel := Control.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.size = Vector2(992, 180)
	panel.draw.connect(func():
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(hud._ink(), 1.0)
		sb.border_color = gt.col("edge")
		sb.set_border_width_all(2)
		sb.set_corner_radius_all(23)
		sb.shadow_color = Color(0, 0, 0, 0.25)
		sb.shadow_size = 10
		sb.shadow_offset = Vector2(0, 8)
		panel.draw_style_box(sb, Rect2(0, 0, 992, 180)))
	bar.add_child(panel)
	var values: Array = s["values"]
	var legal: Array = decision.get("legal", [])
	var pass_action := {}
	var bids := {}
	for a: Dictionary in legal:
		if a["type"] == "pass":
			pass_action = a
		elif a["type"] == "bid":
			bids[int(a["value"])] = a
	var warn: bool = s["warn"]
	var first_focus: Control = null
	if values.is_empty():
		var only := _make_button(Rect2(376, 22, 240, 136), true)
		_set_text(only, "Pass", 40)
		only.pressed.connect(func(): _send(pass_action))
		only.accessibility_name = "Pass"
		bar.add_child(only)
		first_focus = only
	else:
		var minus := _make_button(Rect2(29, 22, 136, 136), false, Color(gt.col("fg"), 0.35))
		_set_text(minus, "−", 62)
		minus.disabled = choice_idx <= 0
		minus.modulate.a = 0.42 if minus.disabled else 1.0
		minus.accessibility_name = "Lower bid"
		minus.pressed.connect(func(): _step(-1))
		bar.add_child(minus)
		var amount := Control.new()
		amount.position = Vector2(181, 22)
		amount.size = Vector2(100, 136)
		amount.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var chosen: int = s["choice"]
		amount.draw.connect(func(): _txt(amount, str(chosen), 50, 68, 76, gt.col("fg"), 0))
		bar.add_child(amount)
		var plus := _make_button(Rect2(297, 22, 136, 136), false, Color(gt.col("fg"), 0.35))
		_set_text(plus, "+", 62)
		plus.disabled = choice_idx >= values.size() - 1
		plus.modulate.a = 0.42 if plus.disabled else 1.0
		plus.accessibility_name = "Increase bid"
		plus.pressed.connect(func(): _step(1))
		bar.add_child(plus)
		var send := _make_button(Rect2(449, 22, 330, 136), not warn, gt.side_color(0))
		var verb: String = s["verb"]
		var tcol: Color = Color(hud._ink(), 1.0) if not warn else gt.side_color(0)
		_set_two_lines(send, verb, str(chosen), tcol)
		send.accessibility_name = "%s, %d" % [verb, chosen]
		send.pressed.connect(func(): _send(bids[chosen]))
		bar.add_child(send)
		var pass_b := _make_button(Rect2(795, 22, 168, 136), warn)
		_set_text(pass_b, "Pass", 40)
		pass_b.accessibility_name = "Pass"
		pass_b.pressed.connect(func(): _send(pass_action))
		bar.add_child(pass_b)
		first_focus = pass_b if warn else send
		if _focus_kind == "plus" and not plus.disabled:
			first_focus = plus
		elif _focus_kind == "minus" and not minus.disabled:
			first_focus = minus
		elif _focus_kind in ["plus", "minus"]:
			first_focus = send
	_focus_kind = ""
	if first_focus != null and hud.is_inside_tree():
		first_focus.grab_focus.call_deferred()

func _set_text(b: Button, text: String, size: int) -> void:
	b.text = text
	b.add_theme_font_size_override("font_size", size)

func _set_two_lines(b: Button, top: String, bottom: String, col: Color) -> void:
	var holder := Control.new()
	holder.set_anchors_preset(Control.PRESET_FULL_RECT)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var font: Font = hud.gt.body_font
	holder.draw.connect(func():
		var cx: float = b.size.x * 0.5
		var size := 34
		while size > 30 and font.get_string_size(top, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x > 306.0:
			size -= 2
		var shown := PlayerNames.ellipsize(top, font, size, 306.0)
		_txt(holder, shown, cx, 48, size, col, 0)
		_txt(holder, bottom, cx, 94, 48, col, 0))
	b.add_child(holder)

func _step(delta: int) -> void:
	_focus_kind = "plus" if delta > 0 else "minus"
	choice_idx += delta
	_bar_dirty = true
	hud.get_tree().process_frame.connect(func(): refresh(), CONNECT_ONE_SHOT)   # never rebuild the button that was just pressed from inside its own signal
	centre.queue_redraw()

func _send(action: Dictionary) -> void:
	if action.is_empty() or Time.get_ticks_msec() < _block_until:
		return
	hud.action_chosen.emit(action.duplicate())
