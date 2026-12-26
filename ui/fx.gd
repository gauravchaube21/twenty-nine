class_name Fx
extends Control
## Screen-space effects. One instance sits behind the 3D cards (reveal decoration, drawn on a canvas layer below the
## 3D scene), another above them (points popups only). Style names come from the theme data.

var gt: GameTheme
var items: Array = []   # {kind, pos, t, life, ...}
var table_top := 0.0    # screen y of the far edge of the table: a decoration that is "masked to the free table" never shows above it
var _mask: Control      # clips the flourish of the sixth table to the table

func setup(t: GameTheme) -> void:
	gt = t
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)

func reveal(pos: Vector2, suit: String, style: String, lamp: Vector2) -> void:
	items.append({"kind": "reveal", "style": style, "pos": pos, "suit": suit, "t": 0.0, "life": 0.72 if style == "flourish" else 1.1, "lamp": lamp})

## A skipped reveal leaves no decoration behind, in the same frame.
func clear_reveals() -> void:
	items = items.filter(func(it): return it["kind"] != "reveal")
	queue_redraw()
	if _mask != null:
		_mask.queue_redraw()

func burst(pos: Vector2, kind: String) -> void:
	if kind.begins_with("points:"):
		items.append({"kind": "points", "pos": pos, "text": "+" + kind.substr(7), "t": 0.0, "life": 1.3})
	elif kind == "thud":
		items.append({"kind": "thud", "pos": pos, "t": 0.0, "life": 0.4})
	elif kind == "marriage":
		items.append({"kind": "reveal", "style": "bloom", "pos": pos, "suit": "h", "t": 0.0, "life": 1.4, "lamp": pos})

func _process(dt: float) -> void:
	size = get_viewport().get_visible_rect().size
	if items.is_empty():
		return
	for it in items:
		it["t"] += dt
	items = items.filter(func(it): return it["t"] < it["life"])
	queue_redraw()
	if _mask != null:
		_mask.position = Vector2(0, table_top)
		_mask.size = Vector2(size.x, maxf(size.y - table_top, 0.0))
		_mask.queue_redraw()

func _ensure_mask() -> void:
	if _mask != null and is_instance_valid(_mask):
		return
	_mask = Control.new()
	_mask.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mask.clip_contents = true
	_mask.draw.connect(_draw_masked)
	add_child(_mask)

func _draw_masked() -> void:
	var sc := size.y / 1080.0
	for it in items:
		if it["kind"] == "reveal" and it["style"] == "flourish":
			_draw_flourish(it, clampf(it["t"] / it["life"], 0.0, 1.0), sc)

func _col_for_suit(s: String) -> Color:
	return gt.col("red") if (s == "h" or s == "d") else gt.col("black").lightened(0.15)

## Soft-edged cone from a narrow far end to a wide near end.
func _beam(far: Vector2, far_half: float, near: Vector2, near_half: float, col: Color, alpha: float) -> void:
	var offs := [-1.0, -0.55, 0.0, 0.55, 1.0]
	var al := [0.0, 0.55, 1.0, 0.55, 0.0]
	var mid := far.lerp(near, 0.6)
	var mid_half := lerpf(far_half, near_half, 0.6)
	# three rows: nothing at the far end, full in the middle, nothing again at the near end
	var rows := [[far, far_half, 0.0], [mid, mid_half, 1.0], [near, near_half, 0.0]]
	for r in range(2):
		for i in range(4):
			var r0: Array = rows[r]
			var r1: Array = rows[r + 1]
			var pts := PackedVector2Array([r0[0] + Vector2(offs[i] * r0[1], 0), r0[0] + Vector2(offs[i + 1] * r0[1], 0),
				r1[0] + Vector2(offs[i + 1] * r1[1], 0), r1[0] + Vector2(offs[i] * r1[1], 0)])
			var cols := PackedColorArray([Color(col, alpha * al[i] * r0[2]), Color(col, alpha * al[i + 1] * r0[2]),
				Color(col, alpha * al[i + 1] * r1[2]), Color(col, alpha * al[i] * r1[2])])
			draw_polygon(pts, cols)

func _petal(centre: Vector2, ang: float, length: float, width: float, col: Color) -> void:
	if length < 2.0 or width < 0.6:
		return
	var pts := PackedVector2Array()
	for i in range(13):
		var u := i / 12.0
		pts.append(Vector2(u * length, -sin(u * PI) * width * (1.0 - 0.25 * u)))
	for i in range(12, -1, -1):
		var u2 := i / 12.0
		pts.append(Vector2(u2 * length, sin(u2 * PI) * width * (1.0 - 0.25 * u2)))
	var xf := Transform2D(ang, centre)
	var out := PackedVector2Array()
	for p in pts:
		out.append(xf * p)
	draw_colored_polygon(out, col)

func _draw() -> void:
	var sc := size.y / 1080.0
	for it in items:
		var u: float = it["t"] / it["life"]
		match it["kind"]:
			"points":
				var p: Vector2 = it["pos"] + Vector2(0, -70 * u * sc - 30 * sc)
				var a := 1.0 - smoothstep(0.6, 1.0, u)
				var f := gt.display_font
				var txt: String = it["text"]
				draw_string_outline(f, p - Vector2(40, 0) * sc, txt, HORIZONTAL_ALIGNMENT_CENTER, 80 * sc, int(54 * sc), 8, Color(0, 0, 0, a * 0.8))
				draw_string(f, p - Vector2(40, 0) * sc, txt, HORIZONTAL_ALIGNMENT_CENTER, 80 * sc, int(54 * sc), Color(gt.col("acc"), a))
			"thud":
				var r := (14.0 + 40.0 * u) * sc
				draw_arc(it["pos"], r, 0, TAU, 40, Color(1, 0.9, 0.7, 0.22 * (1.0 - u)), 2.0 * sc, true)
			"reveal":
				if it["style"] == "flourish":
					_ensure_mask()
					_mask.position = Vector2(0, table_top)
					_mask.size = Vector2(size.x, maxf(size.y - table_top, 0.0))
					_mask.queue_redraw()
				else:
					_draw_reveal(it, u, sc)

## The sixth table's flourish (design/theme_sixth.md): seven gold ribs open like a shell from a point 86 units below the card's
## centre, each 212 long, (i - 3) x 21 degrees from vertical times s; six scallops bowed out by 14 join the tips and a pearl sits on
## every tip. s = 3u^2 - 2u^3, opacity .74 sin(pi u). Drawn in the table mask (nothing above the far edge of the table).
func _draw_flourish(it: Dictionary, u: float, sc: float) -> void:
	var s := u * u * (3.0 - 2.0 * u)
	var a := 0.74 * sin(PI * u)
	if a <= 0.0:
		return
	var origin: Vector2 = (it["pos"] as Vector2) - Vector2(0, table_top) + Vector2(0, 86.0 * sc)
	var gold := Color(gt.col("edge"), a)
	var pearl := Color(gt.col("paper"), a)
	var tips: Array = []
	for i in range(7):
		var ang := deg_to_rad((i - 3) * 21.0) * s
		var tip := origin + Vector2(sin(ang), -cos(ang)) * 212.0 * sc
		tips.append(tip)
		_mask.draw_line(origin, tip, gold, 3.0 * sc, true)
	for i in range(6):
		var p0: Vector2 = tips[i]
		var p1: Vector2 = tips[i + 1]
		var mid := (p0 + p1) * 0.5
		var out := (mid - origin).normalized()
		var ctrl := mid + out * 28.0 * sc          # a quadratic bows half as far as its control point: 14 units at the middle
		var pts := PackedVector2Array()
		for k in range(13):
			var q := k / 12.0
			pts.append(p0.lerp(ctrl, q).lerp(ctrl.lerp(p1, q), q))
		if p0.distance_to(p1) > 1.0:
			_mask.draw_polyline(pts, gold, 3.0 * sc, true)
	for t in tips:
		_mask.draw_circle(t, 6.0 * sc, pearl)

func _ring(c: Vector2, rx: float, ry: float, col: Color, w: float) -> void:
	var pts := PackedVector2Array()
	for i in range(65):
		var a := TAU * i / 64.0
		pts.append(c + Vector2(cos(a) * rx, sin(a) * ry))
	draw_polyline(pts, col, w, true)

## A lemon slice: pale flesh with eight wedges inside a yellow rind.
func _slice(c: Vector2, r: float, rot: float, a: float) -> void:
	if r < 2.0 or a <= 0.0:
		return
	draw_circle(c, r, Color(0.98, 0.80, 0.16, a))
	draw_circle(c, r * 0.86, Color(1.0, 0.95, 0.66, a))
	for i in range(8):
		var ang := rot + TAU * i / 8.0
		draw_line(c + Vector2(cos(ang), sin(ang)) * r * 0.1, c + Vector2(cos(ang), sin(ang)) * r * 0.82, Color(0.93, 0.72, 0.12, a * 0.9), maxf(1.5, r * 0.07), true)
	draw_circle(c, r * 0.1, Color(0.93, 0.72, 0.12, a))

## All reveal decoration sits behind the cards: it frames the big indicator, never covers it.
func _draw_reveal(it: Dictionary, u: float, sc: float) -> void:
	var c: Vector2 = it["pos"]
	var style: String = it["style"]
	var suit_col := _col_for_suit(it["suit"])
	var acc: Color = gt.col("acc")
	var open := smoothstep(0.0, 0.45, u)
	var fade := 1.0 - smoothstep(0.7, 1.0, u)
	match style:
		"lamp_lotus":
			var fl := sin(clampf(u / 0.55, 0.0, 1.0) * PI)
			var lamp: Vector2 = it["lamp"]
			for k in range(5):
				draw_circle(lamp, (50.0 + k * 55.0) * sc * (0.6 + fl), Color(1.0, 0.72, 0.3, 0.05 * fl))
			for ring in range(2):
				var rl := (230.0 + ring * 70.0) * sc * open
				for i in range(12):
					var ang := TAU * i / 12.0 + ring * PI / 12.0 + u * 0.3
					_petal(c, ang, rl, 62.0 * sc * (1.0 + ring * 0.3) * open, Color(Color(1.0, 0.86, 0.5).lerp(suit_col, 0.15 * ring), (0.38 - 0.12 * ring) * fade))
			draw_arc(c, 270.0 * sc * open, 0, TAU, 64, Color(gt.col("gold"), 0.9 * fade), 3.0 * sc, true)
		"inlay":
			# the marble inlay lights up in the suit colour
			for k in range(4):
				_ring(c + Vector2(0, 150 * sc), (280.0 + k * 40.0) * sc * open, (90.0 + k * 14.0) * sc * open, Color(suit_col.lerp(acc, 0.5), (0.5 - k * 0.1) * fade), 3.0 * sc)
			for i in range(16):
				var a := TAU * i / 16.0 + u * 1.2
				var pr := 250.0 * sc * open
				draw_circle(c + Vector2(cos(a) * pr * 1.1, sin(a) * pr * 0.45 + 150 * sc), 4.0 * sc, Color(1, 0.92, 0.6, 0.8 * fade))
		"headlamp":
			# a headlamp sweeps the table from the left, a warm cone
			var sweep := smoothstep(0.0, 0.8, u)
			var x0 := c.x - 700.0 * sc + 1400.0 * sc * sweep
			# a soft beam: strips of vertex colour, bright in the middle and fading to nothing at the sides and the far end
			_beam(Vector2(x0, c.y - 280 * sc), 130.0 * sc, Vector2(x0, c.y + 330 * sc), 600.0 * sc, Color(1.0, 0.86, 0.5), 0.26 * fade)
			_beam(Vector2(x0, c.y - 280 * sc), 50.0 * sc, Vector2(x0, c.y + 330 * sc), 300.0 * sc, Color(1.0, 0.95, 0.75), 0.24 * fade)
		"sail":
			# a string snaps taut and a yellow diamond sail opens behind the card
			var w := 150.0 * sc * smoothstep(0.1, 0.5, u) * (1.0 - 0.0 * u)
			var h := 210.0 * sc * smoothstep(0.1, 0.5, u)
			var dm := PackedVector2Array([c + Vector2(0, -h), c + Vector2(w, 0), c + Vector2(0, h), c + Vector2(-w, 0)])
			# a zero-area diamond (the first 10 percent of the animation) makes the triangulator print "Invalid polygon data"
			if w > 1.0 and h > 1.0:
				draw_colored_polygon(dm, Color(1.0, 0.9, 0.3, 0.85 * fade))
				draw_polyline(dm + PackedVector2Array([dm[0]]), Color("#3364be", fade), 5.0 * sc, true)
			var sag := 54.0 * sc * (1.0 - smoothstep(0.0, 0.3, u))
			var a0 := Vector2(c.x - 300 * sc, c.y + 260 * sc)
			var a1 := c + Vector2(0, h)
			var mid := (a0 + a1) * 0.5 + Vector2(0, sag)
			var pts := PackedVector2Array()
			for i in range(13):
				var q := i / 12.0
				pts.append(a0.lerp(mid, q).lerp(mid.lerp(a1, q), q))
			draw_polyline(pts, Color("#3364be", fade), 3.0 * sc, true)
		"citrus":
			# a ring of lemon slices rolls out from behind the card, inside a wavy ring of blue glaze
			var wave: Array = []
			for i in range(97):
				var ang := TAU * i / 96.0
				var rw := (282.0 + 12.0 * sin(ang * 9.0 + u * 6.0)) * sc * open
				wave.append(c + Vector2(cos(ang) * rw, sin(ang) * rw * 0.82))
			draw_polyline(PackedVector2Array(wave), Color(gt.col("gold"), 0.85 * fade), 5.0 * sc, true)
			for i in range(8):
				var a3 := TAU * (i + 0.5) / 8.0 + u * 0.5
				var rad := (150.0 + 130.0 * smoothstep(0.0, 0.5, u)) * sc
				var sc2 := c + Vector2(cos(a3) * rad, sin(a3) * rad * 0.82)
				_slice(sc2, 40.0 * sc * open, a3 + u * 2.0, fade)
		_:
			for ring in range(2):
				var rl := (200.0 + ring * 70.0) * sc * open
				for i in range(10):
					var ang2 := TAU * i / 10.0 + ring * 0.3
					_petal(c, ang2, rl, 50.0 * sc * open, Color(1, 0.9, 0.6, 0.3 * fade))
