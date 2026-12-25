class_name NameSheet
extends Control
## "Player names": a centred 1120 x 792 sheet (design units) to name the two opponents and the partner by seat.
## Edits a local draft; Save stores all three together, Cancel throws the draft away. Blank = the current table's own name.

signal closed(saved: bool)

const ROWS := [[3, "West", "Opponent", 236.0], [2, "North", "Partner", 386.0], [1, "East", "Opponent", 536.0]]

var gt: GameTheme
var reduced := false
var holder: Control            # design-scaled root (scale = view height / 1080)
var sheet: Panel
var fields := {}               # seat -> LineEdit
var hint: Label
var save_btn: Button
var _kb_shift := 0.0
var _closing := false

func open(theme: GameTheme, skin_style, reduced_motion: bool, parent: Control) -> void:
	gt = theme
	reduced = reduced_motion
	parent.add_child(self)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.45)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	holder = Control.new()
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(holder)
	_layout()
	get_viewport().size_changed.connect(_layout)
	_build(skin_style)
	Audio.sfx("button")
	if reduced:
		modulate.a = 1.0
	else:
		modulate.a = 0.0
		create_tween().tween_property(self, "modulate:a", 1.0, 0.14)

func _layout() -> void:
	var vs := get_viewport().get_visible_rect().size
	var u := vs.y / 1080.0
	var safe := Rect2(Vector2.ZERO, vs)
	if OS.has_feature("mobile"):
		var area := DisplayServer.get_display_safe_area()
		var win := Vector2(get_window().size)
		if area.has_area() and win.x > 0 and win.y > 0:
			safe = Rect2(Vector2(area.position) * (vs / win), Vector2(area.size) * (vs / win)).intersection(safe)
	var w := safe.size.x / u
	holder.scale = Vector2(u, u)
	holder.position = safe.position + Vector2(0, _kb_shift)
	holder.size = Vector2(w, 1080)
	if sheet != null:
		sheet.position = Vector2(w * 0.5 - 560.0, 144)

func _ink() -> Color:
	var c: Color = gt.col("panel")
	return Color(c.r, c.g, c.b, 0.98)

func _lbl(text: String, size_px: int, col: Color, pos: Vector2, display := false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", gt.display_font if display else gt.body_font)
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", col)
	l.position = pos
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

func _btn(text: String, rect: Rect2, size_px: int, primary := false) -> Button:
	var b := Button.new()
	b.text = text
	b.position = rect.position
	b.size = rect.size
	b.add_theme_font_override("font", gt.body_font)
	b.add_theme_font_size_override("font_size", size_px)
	var ink := Color("#12191b")
	var fg: Color = gt.col("fg")
	var acc: Color = gt.col("acc")
	b.add_theme_color_override("font_color", ink if primary else fg)
	b.add_theme_color_override("font_hover_color", ink if primary else fg)
	b.add_theme_color_override("font_pressed_color", ink if primary else fg)
	b.add_theme_color_override("font_disabled_color", Color(fg, 0.5))
	for st in ["normal", "hover", "pressed", "disabled", "focus"]:
		var sb := StyleBoxFlat.new()
		sb.set_corner_radius_all(23)
		sb.set_border_width_all(2 if st != "focus" else 4)
		sb.border_color = acc if st != "focus" else fg
		sb.bg_color = acc if primary else _ink()
		if st == "hover":
			sb.bg_color = sb.bg_color.lightened(0.12)
		elif st == "pressed":
			sb.bg_color = sb.bg_color.lightened(0.22)
		elif st == "disabled":
			sb.bg_color = Color(sb.bg_color, 0.45)
			sb.border_color = Color(acc, 0.3)
		elif st == "focus":
			sb.bg_color = Color(0, 0, 0, 0)
		b.add_theme_stylebox_override(st, sb)
	holder_add(b)
	return b

func holder_add(c: Control) -> void:
	sheet.add_child(c)

func _build(_skin_style) -> void:
	sheet = Panel.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = _ink()
	sb.border_color = gt.col("acc")
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(23)
	sb.shadow_color = Color(0, 0, 0, 0.47)
	sb.shadow_size = 14
	sb.shadow_offset = Vector2(0, 6)
	sheet.add_theme_stylebox_override("panel", sb)
	sheet.size = Vector2(1120, 792)
	holder.add_child(sheet)
	_layout()
	sheet.add_child(_lbl("Player names", 48, gt.col("acc"), Vector2(48, 24), true))
	hint = _lbl("Blank uses the current table's name.", 32, gt.col("fg"), Vector2(48, 98))
	sheet.add_child(hint)
	for row in ROWS:
		var seat: int = row[0]
		var cy: float = row[3]
		var side := seat % 2
		var port := Control.new()
		port.position = Vector2(102.0 - 52.0, cy - 52.0)
		port.size = Vector2(104, 104)
		port.mouse_filter = Control.MOUSE_FILTER_IGNORE
		port.draw.connect(_draw_portrait.bind(port, seat))
		sheet.add_child(port)
		var shape := Control.new()
		shape.position = Vector2(180, cy - 38)
		shape.size = Vector2(30, 76)
		shape.mouse_filter = Control.MOUSE_FILTER_IGNORE
		shape.draw.connect(func():
			var k: Color = gt.side_color(side)
			if side == 0:
				shape.draw_circle(Vector2(12, 38), 10.0, k)
			else:
				shape.draw_colored_polygon(PackedVector2Array([Vector2(12, 24), Vector2(26, 38), Vector2(12, 52), Vector2(-2, 38)]), k))
		sheet.add_child(shape)
		sheet.add_child(_lbl(row[1], 36, gt.col("fg"), Vector2(212, cy - 46)))
		sheet.add_child(_lbl(row[2], 30, Color(gt.col("fg"), 0.8), Vector2(212, cy + 0)))
		var le := LineEdit.new()
		le.position = Vector2(396, cy - 60)
		le.size = Vector2(496, 120)
		le.text = String(PlayerNames.overrides.get(seat, ""))
		le.placeholder_text = gt.default_name(seat)
		le.add_theme_font_override("font", gt.body_font)
		le.add_theme_font_size_override("font_size", 40)
		le.add_theme_color_override("font_color", gt.col("fg"))
		le.add_theme_color_override("font_placeholder_color", Color(gt.col("fg"), 0.45))
		le.add_theme_color_override("caret_color", gt.col("acc"))
		var fs := StyleBoxFlat.new()
		fs.bg_color = Color(0, 0, 0, 0.3)
		fs.set_corner_radius_all(18)
		fs.set_border_width_all(2)
		fs.border_color = Color(gt.col("acc"), 0.6)
		fs.content_margin_left = 22
		fs.content_margin_right = 22
		le.add_theme_stylebox_override("normal", fs)
		var ff: StyleBoxFlat = fs.duplicate()
		ff.border_color = gt.col("acc")
		ff.set_border_width_all(4)
		le.add_theme_stylebox_override("focus", ff)
		le.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
		le.text_changed.connect(func(_t): _validate())
		le.text_submitted.connect(_submitted.bind(seat))
		le.focus_entered.connect(_focused.bind(le))
		sheet.add_child(le)
		fields[seat] = le
		var reset := _btn("Reset", Rect2(912, cy - 60, 164, 120), 34)
		reset.pressed.connect(func():
			Audio.sfx("button")
			le.text = ""
			_validate())
	var cancel := _btn("Cancel", Rect2(524, 636, 248, 120), 38)
	cancel.pressed.connect(func(): finish(false))
	save_btn = _btn("Save", Rect2(792, 636, 284, 120), 38, true)
	save_btn.pressed.connect(func(): finish(true))
	_validate()

func _draw_portrait(c: Control, seat: int) -> void:
	var cen := c.size * 0.5
	c.draw_circle(cen, 52.0, gt.col("edge"))
	var tex: Texture2D = gt.seat_portrait(seat)
	var pts := PackedVector2Array()
	var uvs := PackedVector2Array()
	for i in range(64):
		var a := TAU * i / 64.0
		pts.append(cen + Vector2(cos(a), sin(a)) * 46.0)
		uvs.append(Vector2(0.5, 0.5) + Vector2(cos(a), sin(a)) * 0.5 * (46.0 / 52.0))
	c.draw_colored_polygon(pts, _ink())
	if tex != null:
		c.draw_polygon(pts, PackedColorArray([Color.WHITE]), uvs, tex)

## Enables Save only when all three drafts are valid; the first error replaces the hint.
func _validate() -> void:
	var err := ""
	for seat in fields:
		var v := PlayerNames.validate(fields[seat].text)
		if not v["ok"] and err == "":
			err = String(v["error"])
	hint.text = err if err != "" else "Blank uses the current table's name."
	hint.add_theme_color_override("font_color", gt.col("acc") if err != "" else gt.col("fg"))
	save_btn.disabled = err != ""

func _submitted(_t: String, seat: int) -> void:
	# "Next" moves down the list, "Done" on the last field dismisses the keyboard
	var order := [3, 2, 1]
	var i := order.find(seat)
	if i >= 0 and i + 1 < order.size():
		fields[order[i + 1]].grab_focus()
	else:
		fields[seat].release_focus()
		_kb_hide()

func _focused(le: LineEdit) -> void:
	_scroll_to.call_deferred(le)

## With the keyboard up the focused row scrolls into the unobscured part of the screen (text size unchanged).
func _scroll_to(le: LineEdit) -> void:
	var kb := _kb_height()
	if kb <= 0:
		_kb_shift = 0.0
		_layout()
		return
	var vs := get_viewport().get_visible_rect().size
	var win := Vector2(get_window().size)
	var visible_h := vs.y - kb * vs.y / maxf(win.y, 1.0)
	var u := vs.y / 1080.0
	var bottom := (144.0 + le.position.y + le.size.y + 24.0) * u
	_kb_shift = minf(0.0, visible_h - bottom)
	_layout()

func _kb_height() -> int:
	return DisplayServer.virtual_keyboard_get_height() if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD) else 0

func _kb_hide() -> void:
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		DisplayServer.virtual_keyboard_hide()

func keyboard_open() -> bool:
	return _kb_height() > 0

## Back: the keyboard first, then the sheet.
func back() -> void:
	if keyboard_open():
		_kb_hide()
		for seat in fields:
			fields[seat].release_focus()
		_kb_shift = 0.0
		_layout()
		return
	finish(false)

func finish(save: bool) -> void:
	if _closing:
		return
	_closing = true
	_kb_hide()
	if save:
		Audio.sfx("button")
		var d := {}
		for seat in fields:
			var v := PlayerNames.validate(fields[seat].text)
			if v["ok"] and String(v["text"]) != "":
				d[str(seat)] = v["text"]
		PlayerNames.load_from(d)
	if reduced:
		closed.emit(save)
		queue_free()
		return
	var tw := create_tween()
	tw.tween_property(self, "modulate:a", 0.0, 0.1)
	tw.tween_callback(func():
		closed.emit(save)
		queue_free())
