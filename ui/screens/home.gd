class_name HomeScreen
extends Control
## The home screen of 1.4 (design/direction_1_4.md, "Home"): the wordmark, Continue or New game, Play with friends, one panel with
## the quiet choices, and a fan of three cards on the right. Everything is laid out in design units (1080 high, W wide) in the OS safe
## rectangle, the same units as the table, so the picture behind it is the table's own crop (bottom centred, the theme's zoom).
## `entries` lists what is shown: [{id, label, icon, call}]; the shell decides which exist (saved game, Android, friends).

signal chosen(id: String)

const FAN_CARD := Vector2(278, 406)

var skin: GameTheme
var W := 1920.0
var L := 120.0
var stage: Control                 # the design-unit root
var buttons := {}                  # id -> Button
var primary: Button
var friends: Button
var fan: Control
var fan_base := Vector2.ZERO
var error_label: Label
var _style: RefCounted

## entries: [{id, label, icon}] in reading order; `lower` ids go into the panel of quiet choices; `with_friends` false drops that row.
func setup(skin_: GameTheme, rect: Rect2, unit: float, primary_entry: Dictionary, friends_entry: Dictionary, lower: Array, faces: Array, storage_error: bool) -> void:
	skin = skin_
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = rect.position
	size = rect.size
	W = rect.size.x / unit
	L = maxf(80.0, W * 0.5 - 840.0)
	stage = Control.new()
	stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage.scale = Vector2(unit, unit)
	stage.size = Vector2(W, 1080)
	add_child(stage)
	var has_friends := not friends_entry.is_empty()
	_ornament()
	_wordmark()
	var py := 370.0 if has_friends else 458.0
	primary = _action(primary_entry, Rect2(L, py, 632, 152), true)
	if has_friends:
		friends = _action(friends_entry, Rect2(L, 554, 632, 144), false)
	_lower(lower)
	_fan(faces)
	error_label = Label.new()
	error_label.text = "Could not write to storage. Changes may be lost when you exit."
	error_label.add_theme_font_override("font", skin.body_font)
	error_label.add_theme_font_size_override("font_size", 32)
	error_label.add_theme_color_override("font_color", skin.col("fg"))
	error_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	error_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	error_label.add_theme_stylebox_override("normal", _box(Color(_ink(), 1.0), skin.col("edge")))
	error_label.position = Vector2(L, 723)
	error_label.size = Vector2(W - 2.0 * L, 64)
	error_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	error_label.visible = storage_error
	stage.add_child(error_label)

func _ink() -> Color:
	var c: Color = skin.col("panel")
	return Color(c.r, c.g, c.b, 1.0)

func _box(fill: Color, edge: Color, width := 2) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = edge
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(23)
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = 10
	sb.shadow_offset = Vector2(0, 8)
	return sb

# --- the top of the column -------------------------------------------------------------------------------

func _ornament() -> void:
	var orn := Control.new()
	orn.mouse_filter = Control.MOUSE_FILTER_IGNORE
	orn.position = Vector2(L, 106)
	orn.size = Vector2(632, 50)
	var us: Color = skin.side_color(0)
	orn.draw.connect(func():
		var c := Vector2(316, 25)
		var poly := PackedVector2Array()
		for p in SvgPath.suit_polygon("h"):
			poly.append(c + (p - Vector2(50, 50)) * 0.36)
		orn.draw_colored_polygon(poly, us)
		var edge: Color = skin.col("edge")
		orn.draw_rect(Rect2(c.x - 18 - 20 - 114, c.y - 1, 114, 2), edge)
		orn.draw_rect(Rect2(c.x + 18 + 20, c.y - 1, 114, 2), edge))
	stage.add_child(orn)

func _wordmark() -> void:
	var mark := Control.new()
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mark.position = Vector2(L, 186)
	mark.size = Vector2(632, 122)
	var font: Font = skin.display_font
	var us: Color = skin.side_color(0)
	mark.draw.connect(func():
		var size_px := 100
		while size_px > 86 and font.get_string_size("Twenty-Nine", HORIZONTAL_ALIGNMENT_LEFT, -1, size_px).x > 632.0:
			size_px -= 2      # a wider display face steps down to 86
		var w := font.get_string_size("Twenty-Nine", HORIZONTAL_ALIGNMENT_LEFT, -1, size_px).x
		var base := 61.0 + (font.get_ascent(size_px) - font.get_descent(size_px)) * 0.5
		var x := 316.0 - w * 0.5
		for k in range(4):      # a soft shadow, 4 down, about 18 wide
			var spread := 3.0 + k * 3.0
			mark.draw_string(font, Vector2(x, base + 4.0 + spread * 0.4), "Twenty-Nine", HORIZONTAL_ALIGNMENT_LEFT, -1, size_px, Color(0, 0, 0, 0.16 - k * 0.03))
		mark.draw_string(font, Vector2(x, base), "Twenty-Nine", HORIZONTAL_ALIGNMENT_LEFT, -1, size_px, us))
	stage.add_child(mark)

# --- buttons ------------------------------------------------------------------------------------------------

func _focus_box() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.border_color = skin.col("fg")
	sb.set_border_width_all(5)
	sb.set_corner_radius_all(27)
	for side in [SIDE_LEFT, SIDE_RIGHT, SIDE_TOP, SIDE_BOTTOM]:
		sb.set_expand_margin(side, 4.0)
	return sb

func _darker(c: Color) -> Color:
	return Color(c.r * 0.81, c.g * 0.81, c.b * 0.81, c.a)

## A play row: the icon and the label together in the middle, both 42 high with a 22 gap.
func _action(entry: Dictionary, rect: Rect2, solid: bool) -> Button:
	var b := Button.new()
	b.position = rect.position
	b.size = rect.size
	b.focus_mode = Control.FOCUS_ALL
	var us: Color = skin.side_color(0)
	var ink := _ink()
	var fill := us if solid else ink
	var edge := us if solid else skin.col("edge")
	for st in ["normal", "hover", "disabled"]:
		b.add_theme_stylebox_override(st, _box(fill, edge))
	b.add_theme_stylebox_override("pressed", _box(_darker(fill), edge))
	b.add_theme_stylebox_override("focus", _focus_box())
	var txt: Color = ink if solid else skin.col("fg")
	var label: String = entry["label"]
	var icon: String = entry["icon"]
	b.accessibility_name = label
	b.draw.connect(func():
		var font: Font = skin.body_font
		var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 42).x
		var total := 42.0 + 22.0 + tw
		var x := b.size.x * 0.5 - total * 0.5
		var cy := b.size.y * 0.5
		_icon(b, icon, Vector2(x + 21.0, cy), 42.0, txt)
		b.draw_string(font, Vector2(x + 64.0, cy + (font.get_ascent(42) - font.get_descent(42)) * 0.5), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 42, txt))
	b.pressed.connect(func():
		Audio.sfx("button")
		chosen.emit(String(entry["id"])))
	stage.add_child(b)
	buttons[entry["id"]] = b
	return b

func _lower(entries: Array) -> void:
	var rect := Rect2(L, 812, W - 2.0 * L, 148)
	var panel := Control.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = rect.position
	panel.size = rect.size
	var n := entries.size()
	panel.draw.connect(func():
		panel.draw_style_box(_box(_ink(), skin.col("edge")), Rect2(Vector2.ZERO, rect.size))
		for j in range(1, n):
			var x := rect.size.x * j / n
			panel.draw_rect(Rect2(x - 1.0, 74.0 - 36.0, 2, 72), Color(1, 1, 1, 0.2)))
	stage.add_child(panel)
	var us: Color = skin.side_color(0)
	for j in range(n):
		var entry: Dictionary = entries[j]
		var b := Button.new()
		b.flat = false
		b.focus_mode = Control.FOCUS_ALL
		b.position = Vector2(rect.position.x + rect.size.x * j / n, rect.position.y)
		b.size = Vector2(rect.size.x / n, rect.size.y)
		var none := StyleBoxEmpty.new()
		var hover := StyleBoxFlat.new()
		hover.bg_color = Color(1, 1, 1, 0.07)
		hover.set_corner_radius_all(20)
		var press := StyleBoxFlat.new()
		press.bg_color = Color(0, 0, 0, 0.19)
		press.set_corner_radius_all(20)
		b.add_theme_stylebox_override("normal", none)
		b.add_theme_stylebox_override("hover", hover)
		b.add_theme_stylebox_override("pressed", press)
		b.add_theme_stylebox_override("disabled", none)
		b.add_theme_stylebox_override("focus", _focus_box())
		var label: String = entry["label"]
		var icon: String = entry["icon"]
		b.accessibility_name = label
		b.draw.connect(func():
			var font: Font = skin.body_font
			var w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 36).x
			var cx := b.size.x * 0.5
			_icon(b, icon, Vector2(cx, 49.0), 40.0, us)
			b.draw_string(font, Vector2(cx - w * 0.5, 101.0 + (font.get_ascent(36) - font.get_descent(36)) * 0.5), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 36, skin.col("fg")))
		b.pressed.connect(func():
			Audio.sfx("button")
			chosen.emit(String(entry["id"])))
		stage.add_child(b)
		buttons[entry["id"]] = b

# --- icons (line icons, drawn so they never depend on a font) -----------------------------------------------------

func _icon(c: CanvasItem, kind: String, at: Vector2, size_px: float, col: Color) -> void:
	var k := size_px / 48.0
	var w := 3.5 * k
	var o := at - Vector2(24, 24) * k
	var p := func(x: float, y: float) -> Vector2: return o + Vector2(x, y) * k
	match kind:
		"play":
			c.draw_colored_polygon(PackedVector2Array([p.call(15, 7), p.call(40, 24), p.call(15, 41)]), col)
		"friends":
			c.draw_arc(p.call(15, 16), 7.0 * k, 0, TAU, 24, col, w, true)
			c.draw_arc(p.call(15, 38), 13.0 * k, PI, TAU, 16, col, w, true)
			c.draw_arc(p.call(30, 16), 7.0 * k, -PI * 0.5, PI * 0.5, 12, col, w, true)
			c.draw_polyline(_quad3(p.call(34, 28), p.call(45, 28), p.call(45, 38)), col, w, true)
		"new":
			c.draw_arc(p.call(24, 24), 21.0 * k, 0, TAU, 40, col, w, true)
			c.draw_line(p.call(24, 12), p.call(24, 36), col, w, true)
			c.draw_line(p.call(12, 24), p.call(36, 24), col, w, true)
		"lesson":
			c.draw_polyline(PackedVector2Array([p.call(24, 12), p.call(14, 7), p.call(3, 8), p.call(3, 37), p.call(14, 34), p.call(24, 41), p.call(34, 34), p.call(45, 37), p.call(45, 8), p.call(34, 7), p.call(24, 12)]), col, w, true)
			c.draw_line(p.call(24, 12), p.call(24, 41), col, w, true)
		"stats":
			for r in [[6, 26, 7, 13], [21, 16, 7, 23], [36, 6, 7, 33]]:
				c.draw_rect(Rect2(p.call(r[0], r[1]), Vector2(r[2], r[3]) * k), col, false, w)
		"settings":
			c.draw_line(p.call(4, 13), p.call(12, 13), col, w, true)
			c.draw_line(p.call(22, 13), p.call(44, 13), col, w, true)
			c.draw_line(p.call(4, 35), p.call(26, 35), col, w, true)
			c.draw_line(p.call(36, 35), p.call(44, 35), col, w, true)
			c.draw_arc(p.call(17, 13), 5.0 * k, 0, TAU, 20, col, w, true)
			c.draw_arc(p.call(31, 35), 5.0 * k, 0, TAU, 20, col, w, true)
		"exit":
			c.draw_polyline(PackedVector2Array([p.call(22, 6), p.call(6, 6), p.call(6, 42), p.call(22, 42)]), col, w, true)
			c.draw_line(p.call(17, 24), p.call(43, 24), col, w, true)
			c.draw_polyline(PackedVector2Array([p.call(33, 14), p.call(43, 24), p.call(33, 34)]), col, w, true)

static func _quad3(a: Vector2, ctrl: Vector2, b: Vector2) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(13):
		var u := i / 12.0
		out.append(a.lerp(ctrl, u).lerp(ctrl.lerp(b, u), u))
	return out

# --- the fan ---------------------------------------------------------------------------------------------------------

const ROUND_SHADER := "shader_type canvas_item;\nuniform vec2 box = vec2(278.0, 406.0);\nuniform float radius = 18.0;\nvoid fragment() {\n\tvec2 q = abs(UV - 0.5) * box - (box * 0.5 - vec2(radius));\n\tfloat d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;\n\tvec4 c = texture(TEXTURE, UV);\n\tc.a *= 1.0 - smoothstep(-0.7, 0.7, d);\n\tCOLOR = c;\n}\n"

## faces = [texture of the nine of hearts, texture of the jack of spades] (may be empty: only the back is shown).
func _fan(faces: Array) -> void:
	var f := minf(1.2, 0.82 + (W - 1440.0) / 1200.0)
	var a := W - L - 364.0 * f
	fan_base = Vector2(a, 421.0)
	fan = Control.new()
	fan.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fan.position = fan_base
	stage.add_child(fan)
	var shader := Shader.new()
	shader.code = ROUND_SHADER
	var specs := [[Vector2(-168, 42), -17.0, "back"], [Vector2(168, 42), 17.0, "9h"], [Vector2(0, 0), 0.0, "Js"]]
	for spec in specs:
		var which: String = spec[2]
		var sz := FAN_CARD * f
		var card := Control.new()
		card.mouse_filter = Control.MOUSE_FILTER_IGNORE
		card.size = sz
		card.pivot_offset = sz * 0.5
		card.position = (spec[0] as Vector2) * f - sz * 0.5
		card.rotation_degrees = spec[1]
		var radius := 18.0 * f
		card.draw.connect(func():
			# two black shadows, (0,4) blur 6 at .38 and (0,25) blur 42 at .50, scaled with the card; the back gets its 6-unit edge
			for sh in [[4.0, 6.0, 0.38], [25.0, 42.0, 0.50]]:
				var sb := StyleBoxFlat.new()
				sb.bg_color = Color(0, 0, 0, 1)
				sb.set_corner_radius_all(int(radius))
				sb.shadow_color = Color(0, 0, 0, sh[2])
				sb.shadow_size = int(sh[1] * f)
				sb.shadow_offset = Vector2(0, sh[0] * f)
				card.draw_style_box(sb, Rect2(Vector2.ZERO, sz))
			if which == "back":
				var rim := StyleBoxFlat.new()
				rim.bg_color = skin.col("edge")
				rim.set_corner_radius_all(int(radius))
				card.draw_style_box(rim, Rect2(Vector2.ZERO, sz)))
		fan.add_child(card)
		var tex: Texture2D = skin.back_tex
		if which == "9h":
			tex = faces[0] if faces.size() > 0 else null
		elif which == "Js":
			tex = faces[1] if faces.size() > 1 else null
		if tex == null:
			continue
		var inset := 6.0 * f if which == "back" else 0.0
		var pic := TextureRect.new()
		pic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pic.position = Vector2(inset, inset)
		pic.size = sz - Vector2(inset, inset) * 2.0
		pic.texture = tex
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_SCALE
		var mat := ShaderMaterial.new()
		mat.shader = shader
		mat.set_shader_parameter("box", pic.size)
		mat.set_shader_parameter("radius", radius - inset)
		pic.material = mat
		card.add_child(pic)

## The one idle movement: the three cards rise 12 over 6000 ms and settle back over 6000, each half smooth, in real time.
## `still` (reduced motion) holds them at rest.
func tick(still: bool) -> void:
	if fan == null or not is_instance_valid(fan):
		return
	if still:
		fan.position = fan_base
		return
	var t := fposmod(Time.get_ticks_msec(), 12000.0)
	var u := t / 6000.0 if t < 6000.0 else 1.0 - (t - 6000.0) / 6000.0
	var s := u * u * (3.0 - 2.0 * u)
	fan.position = fan_base - Vector2(0, 12.0 * s)
