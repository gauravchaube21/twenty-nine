class_name SinglePanels
extends RefCounted
## The single hand of 1.4 (design/direction_1_4.md, "Single hand"): the offer after the second packet round, the note while another seat
## decides, the announcement while the partner's place is cleared, and the line of the player who sits out.
## State lives here (this object outlives the HUD's widgets); `build()` makes the widgets again after a theme switch.

var hud: Hud
var offer := {}                  # {actor, stake}: the offer is going round (public: every seat sees whose turn it is)
var decision := {}               # {legal, ctx} while the local player answers
var announce := {}               # {lines: [..], seats: [..], alpha}: the announcement of the clearing
var sitting_out := -1            # the seat of the partner who left the table (hand end), -1 when nobody
var declarer := -1
var offer_c: Control
var choice_c: Control
var announce_c: Control
var note_c: Control
var _fade := 1.0
var _fade_tween: Tween
var _block_until := 0

func _init(h: Hud) -> void:
	hud = h

func active() -> bool:
	return not offer.is_empty()

# --- state -------------------------------------------------------------------------------------------

func set_offer(m: Dictionary) -> void:
	var was := not offer.is_empty()
	offer = m
	if m.is_empty():
		decision = {}
		if was and offer_c != null and is_instance_valid(offer_c) and offer_c.visible and not hud.board.reduced:
			_fade_out(0.1)                 # four declines clear the sheet in 100
		else:
			_fade = 0.0
	elif not was:
		_fade_in()
	refresh()

func set_decision(legal: Array, ctx: Dictionary) -> void:
	decision = {"legal": legal, "ctx": ctx}
	if offer.is_empty():
		offer = {"actor": hud.board.local_seat, "stake": int(ctx.get("stake", 6))}
		_fade_in()
	offer["big"] = true
	rebuild_choice()
	refresh()

func clear_decision() -> void:
	decision = {}
	rebuild_choice()
	refresh()

func set_sitting_out(seat: int, by: int) -> void:
	sitting_out = seat
	declarer = by
	refresh()

func _fade_in() -> void:
	if _fade_tween != null and _fade_tween.is_valid():
		_fade_tween.kill()
	if hud.board.reduced or offer_c == null or not is_instance_valid(offer_c):
		_fade = 1.0
		return
	_fade = 0.0
	_fade_tween = offer_c.create_tween()
	_fade_tween.tween_method(func(v: float): _set_fade(v), 0.0, 1.0, 0.12).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

func _fade_out(sec: float) -> void:
	if _fade_tween != null and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = offer_c.create_tween()
	_fade_tween.tween_method(func(v: float): _set_fade(v), _fade, 0.0, sec)
	_fade_tween.tween_callback(func(): refresh())

func _set_fade(v: float) -> void:
	_fade = v
	if is_instance_valid(offer_c):
		offer_c.modulate.a = v
	if is_instance_valid(choice_c):
		choice_c.modulate.a = v

# --- the clearing: the controller drives the clock, the board's block calls this every frame -------------------------

func clear_begin(lines: Array, seats: Array) -> void:
	announce = {"lines": lines, "seats": seats, "alpha": 0.0}
	refresh()

func clear_frame(ms: float, reduced: bool) -> void:
	if announce.is_empty():
		return
	# the offer leaves in the first 120; the announcement is in from 120 to 920, 100 in and 120 out, smooth
	if not offer.is_empty() or _fade > 0.0:
		var out := 0.0 if reduced else 1.0 - _s(ms / 120.0)
		if reduced or ms >= 120.0:
			out = 0.0
		_set_fade(out)
	var u := ms - 120.0
	var a := 0.0
	if u > 0.0:
		a = 1.0 if reduced else _s(u / 100.0) * (1.0 - _s((u - 680.0) / 120.0))
		if reduced and u >= 800.0:
			a = 0.0
	announce["alpha"] = a
	announce_c.queue_redraw()

func clear_end() -> void:
	announce = {}
	offer = {}
	decision = {}
	_fade = 0.0
	if is_instance_valid(announce_c):
		announce_c.queue_redraw()
	rebuild_choice()
	refresh()

static func _s(x: float) -> float:
	var k := clampf(x, 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)

# --- widgets -----------------------------------------------------------------------------------------------------

func build(ui: Control) -> void:
	offer_c = Control.new()
	offer_c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	offer_c.draw.connect(_draw_offer)
	ui.add_child(offer_c)
	choice_c = Control.new()
	choice_c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(choice_c)
	announce_c = Control.new()
	announce_c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	announce_c.draw.connect(_draw_announce)
	ui.add_child(announce_c)
	note_c = Control.new()
	note_c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	note_c.draw.connect(_draw_note)
	ui.add_child(note_c)
	rebuild_choice()
	refresh()

func layout(W: float) -> void:
	if offer_c == null or not is_instance_valid(offer_c):
		return
	var c := W * 0.5
	offer_c.position = Vector2(c - 320, 388)
	offer_c.size = Vector2(640, 236)
	choice_c.position = Vector2(c - 320, 642)
	choice_c.size = Vector2(640, 164)
	announce_c.position = Vector2(c - 320, 428)
	announce_c.size = Vector2(640, 144)
	note_c.position = Vector2(c - 460, 900)
	note_c.size = Vector2(920, 100)
	refresh()

func _local() -> int:
	return hud.board.local_seat

func _answering() -> bool:
	return not decision.is_empty()

## The big offer panel stays (without its buttons) while the answer is being given and while it fades out.
func _big() -> bool:
	return _answering() or bool(offer.get("big", false))

func refresh() -> void:
	if offer_c == null or not is_instance_valid(offer_c):
		return
	var show := not offer.is_empty() and (_fade > 0.0 or not hud.board.reduced)
	offer_c.visible = not offer.is_empty() or _fade > 0.0
	choice_c.visible = _answering()
	announce_c.visible = not announce.is_empty()
	note_c.visible = sitting_out >= 0 and sitting_out == _local()
	offer_c.modulate.a = _fade if not offer.is_empty() or _fade > 0.0 else 1.0
	offer_c.position.y = 388.0 if _big() else 432.0
	offer_c.size = Vector2(640, 236 if _big() else 132)
	offer_c.queue_redraw()
	announce_c.queue_redraw()
	note_c.queue_redraw()
	if show:
		offer_c.accessibility_name = _description()

func _description() -> String:
	if _answering():
		return "Play alone? Win all eight tricks, no trump. You lead and %s sits out. All eight scores %d game points, losing one trick loses %d." % [
			hud.gt.seat_name((_local() + 2) % 4), int(offer.get("stake", 6)), int(offer.get("stake", 6))]
	return "%s is deciding about a single hand for %d game points." % [hud.gt.seat_name(int(offer.get("actor", 0))), int(offer.get("stake", 6))]

# --- drawing --------------------------------------------------------------------------------------------------------

func _txt(c: CanvasItem, text: String, x: float, y: float, size: int, col: Color, align := 0) -> float:
	var font: Font = hud.gt.body_font
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var left := x - (w * 0.5 if align == 0 else (w if align > 0 else 0.0))
	c.draw_string(font, Vector2(left, y + (font.get_ascent(size) - font.get_descent(size)) * 0.5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)
	return w

func _panel(c: CanvasItem, r: Rect2, edge: Color) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(hud._ink(), 1.0)
	sb.border_color = edge
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 8)
	c.draw_style_box(sb, r)

func _side(seat: int) -> int:
	return posmod(seat - _local(), 2)

## mark + name + tail, centred on x as one group; the name is fitted into what is left of `width`.
func _group(c: CanvasItem, seat: int, head: String, tail: String, x: float, y: float, size: int, col: Color, width: float) -> void:
	var gt: GameTheme = hud.gt
	var font: Font = gt.body_font
	var hw := font.get_string_size(head, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x if head != "" else 0.0
	var tw := font.get_string_size(tail, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x if tail != "" else 0.0
	var mark_w := 40.0
	var is_you := seat == _local()
	var parts: Array = ["You", "", size] if is_you else PlayerNames.fit_row(seat, gt, font, size, width - hw - tw - mark_w)
	var nw := font.get_string_size(String(parts[0]) + String(parts[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, int(parts[2])).x
	var total := hw + mark_w + nw + tw
	var x0 := x - total * 0.5
	if head != "":
		_txt(c, head, x0, y, size, col, -1)
	hud._mark(c, _side(seat), Vector2(x0 + hw + 10.0, y), 20.0, gt.side_color(_side(seat)))
	var used: float = _txt(c, parts[0], x0 + hw + mark_w, y, int(parts[2]), col, -1)
	if parts[1] != "":
		used += _txt(c, parts[1], x0 + hw + mark_w + used, y, int(parts[2]), col, -1)
	if tail != "":
		_txt(c, tail, x0 + hw + mark_w + used, y, size, col, -1)

func _draw_offer() -> void:
	if offer.is_empty() and _fade <= 0.0:
		return
	var gt: GameTheme = hud.gt
	var fg: Color = gt.col("fg")
	var acc: Color = gt.col("acc")
	var stake := int(offer.get("stake", 6))
	if _big():
		_panel(offer_c, Rect2(0, 0, 640, 236), gt.col("edge"))
		_txt(offer_c, "Play alone?", 320, 45, 48, acc, 0)
		_txt(offer_c, "Win all 8 tricks. No trump.", 320, 99, 34, fg, 0)
		var partner := (_local() + 2) % 4
		_group(offer_c, partner, "You lead. ", " sits out.", 320, 144, 32, fg, 592.0)
		offer_c.draw_rect(Rect2(24, 173, 592, 2), Color(1, 1, 1, 0.2))
		var left := "All 8 · +%d game points" % stake
		var right := "Lose one · −%d" % stake
		var font: Font = gt.body_font
		var sz := 32
		while sz > 30 and font.get_string_size(left, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x > 354.0:
			sz -= 1
		_txt(offer_c, left, 201, 203, sz, gt.side_color(0), 0)
		_txt(offer_c, right, 503, 203, 32, fg, 0)
		return
	_panel(offer_c, Rect2(0, 0, 640, 132), gt.col("edge"))
	var actor := int(offer.get("actor", -1))
	if actor >= 0:
		_group(offer_c, actor, "", " is deciding", 320, 48, 40, fg, 600.0)
	_txt(offer_c, "Single hand · %d game points" % stake, 320, 102, 32, fg, 0)

func _draw_announce() -> void:
	if announce.is_empty():
		return
	var a: float = float(announce.get("alpha", 0.0))
	if a <= 0.0:
		return
	var gt: GameTheme = hud.gt
	announce_c.modulate.a = a
	_panel(announce_c, Rect2(0, 0, 640, 144), gt.col("edge"))
	var lines: Array = announce["lines"]
	var seats: Array = announce["seats"]
	var fg: Color = gt.col("fg")
	_group(announce_c, int(seats[0]), "", String(lines[0]), 320, 44, 40, fg, 600.0)
	_group(announce_c, int(seats[1]), "", String(lines[1]), 320, 100, 34, fg, 600.0)

func _draw_note() -> void:
	if sitting_out < 0 or sitting_out != _local():
		return
	var gt: GameTheme = hud.gt
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(hud._ink(), 1.0)
	sb.border_color = gt.col("edge")
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	note_c.draw_style_box(sb, Rect2(150, 20, 620, 64))
	_txt(note_c, "You sit out. The hand plays by itself.", 460, 52, 32, gt.col("fg"), 0)

# --- the two buttons of the offer -------------------------------------------------------------------------------------

func rebuild_choice() -> void:
	if choice_c == null or not is_instance_valid(choice_c):
		return
	for ch in choice_c.get_children():
		choice_c.remove_child(ch)
		ch.queue_free()
	if not _answering():
		return
	var gt: GameTheme = hud.gt
	var ink := Color(hud._ink(), 1.0)
	var panel := Control.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.size = Vector2(640, 164)
	panel.draw.connect(func(): _panel(panel, Rect2(0, 0, 640, 164), gt.col("edge")))
	choice_c.add_child(panel)
	var skip := {}
	var single := {}
	for a: Dictionary in decision["legal"]:
		if a["type"] == "skip":
			skip = a
		elif a["type"] == "single":
			single = a
	var decline := _button(Rect2(18, 14, 294, 136), "Decline", false)
	decline.accessibility_name = "Decline: keep the hand as it is"
	decline.pressed.connect(func(): _send(skip, true))
	choice_c.add_child(decline)
	var alone := _button(Rect2(328, 14, 294, 136), "Play alone", true)
	alone.accessibility_name = "Play alone, win all eight tricks"
	alone.pressed.connect(func(): _send(single, false))
	choice_c.add_child(alone)
	if hud.is_inside_tree():
		decline.grab_focus.call_deferred()      # Decline is focused first: nothing is declared by accident
	choice_c.modulate.a = _fade if _fade > 0.0 else 1.0

func _button(rect: Rect2, text: String, solid: bool) -> Button:
	var gt: GameTheme = hud.gt
	var ink := Color(hud._ink(), 1.0)
	var us: Color = gt.side_color(0)
	var b := Button.new()
	b.position = rect.position
	b.size = rect.size
	b.text = text
	b.focus_mode = Control.FOCUS_ALL
	b.add_theme_font_override("font", gt.body_font)
	b.add_theme_font_size_override("font_size", 40)
	var fill := us if solid else ink
	var edge := us if solid else Color(gt.col("fg"), 0.45)
	for st in ["normal", "hover", "disabled"]:
		b.add_theme_stylebox_override(st, _style(fill, edge))
	b.add_theme_stylebox_override("pressed", _style(Color(fill.r * 0.81, fill.g * 0.81, fill.b * 0.81, 1.0), edge))
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = gt.col("fg")
	focus.set_border_width_all(5)
	focus.set_corner_radius_all(27)
	focus.expand_margin_left = 4
	focus.expand_margin_right = 4
	focus.expand_margin_top = 4
	focus.expand_margin_bottom = 4
	b.add_theme_stylebox_override("focus", focus)
	var txt: Color = ink if solid else gt.col("fg")
	for k in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_disabled_color"]:
		b.add_theme_color_override(k, txt)
	return b

func _style(fill: Color, edge: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = edge
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	return sb

func _send(action: Dictionary, quiet: bool) -> void:
	if action.is_empty() or Time.get_ticks_msec() < _block_until:
		return
	if quiet:
		Audio.sfx("button", -6.0)          # declining: a quiet button, then the next turn follows
	hud.action_chosen.emit(action.duplicate())
