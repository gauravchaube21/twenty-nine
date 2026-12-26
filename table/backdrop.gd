class_name Backdrop
extends Control
## Painted backdrop, cover-cropped (centred) from 4:3 to 21:9, with the theme's ambient effect on top.
## Ambient styles (theme.json "ambient"): rain, fireflies, passing_lights, kite, leaf_shade.

var tex_rect: TextureRect
var rail: TextureRect
var rain: ColorRect
var amb: Control
var lamps: Array[TextureRect] = []
var lamp_defs: Array = []
var mat: ShaderMaterial
var img_size := Vector2(1664, 928)
var style := ""
var gt: GameTheme
var _t := 0.0
var quiet := false                  # reduced motion: the water reflection stays at its first frame
var _glint: GradientTexture2D
var _rng := RandomNumberGenerator.new()
var _items: Array = []
var _petals: Array = []

## Plaster only: nothing below this picture height (the table's far edge is at about 0.465), nothing inside the arch (x 0.2 to 0.43).
const WALL_BOTTOM := 0.43
## [x, y, direction (rad), leaves] of the clusters, in picture units
const LEAF_CLUSTERS := [[0.56, 0.05, 1.9, 5], [0.78, 0.04, 1.6, 6], [0.93, 0.12, 2.1, 5], [0.68, 0.22, 1.7, 4], [0.88, 0.30, 1.9, 4], [0.07, 0.07, 1.3, 4], [0.14, 0.30, 1.5, 4]]

## `ambient` false = a still picture (the home screen: no reflection, no leaves, no rain).
func setup(theme: GameTheme, ambient := true) -> void:
	gt = theme
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	img_size = Vector2(theme.backdrop.get_width(), theme.backdrop.get_height())
	tex_rect = TextureRect.new()
	tex_rect.texture = theme.backdrop
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_SCALE
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mat = ShaderMaterial.new()
	mat.shader = load("res://table/backdrop.gdshader")
	var b: Dictionary = theme.data["backdrop"]
	mat.set_shader_parameter("brightness", b["brightness"])
	mat.set_shader_parameter("saturation", b["saturation"])
	mat.set_shader_parameter("vignette", b["vignette"])
	mat.set_shader_parameter("glow_col", Color(theme.col("glow")))
	mat.set_shader_parameter("glow_amt", float(b.get("glow_amt", 0.4)))
	tex_rect.material = mat
	add_child(tex_rect)
	# a table that sits low in its painting is panned up (theme.json backdrop.pan): the near rail is then extended below
	rail = TextureRect.new()
	var at := AtlasTexture.new()
	at.atlas = theme.backdrop
	at.region = Rect2(0, img_size.y - 6.0, img_size.x, 6.0)
	rail.texture = at
	rail.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rail.stretch_mode = TextureRect.STRETCH_SCALE
	rail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rail.material = mat
	rail.visible = false
	add_child(rail)
	style = String(theme.data.get("ambient", "")) if ambient else ""
	_rng.seed = 7
	if style == "rain":
		rain = ColorRect.new()
		rain.set_anchors_preset(Control.PRESET_FULL_RECT)
		rain.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var rm := ShaderMaterial.new()
		rm.shader = load("res://table/rain.gdshader")
		rain.material = rm
		add_child(rain)
	lamp_defs = theme.data.get("lamps", []) if ambient else []
	var grad := Gradient.new()
	grad.set_color(0, Color(1.0, 0.82, 0.5, 1.0))
	grad.set_color(1, Color(1.0, 0.6, 0.2, 0.0))
	var gtex := GradientTexture2D.new()
	gtex.gradient = grad
	gtex.fill = GradientTexture2D.FILL_RADIAL
	gtex.fill_from = Vector2(0.5, 0.5)
	gtex.fill_to = Vector2(1.0, 0.5)
	gtex.width = 128
	gtex.height = 128
	for d in lamp_defs:
		var l := TextureRect.new()
		l.texture = gtex
		l.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var cm := CanvasItemMaterial.new()
		cm.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
		l.material = cm
		add_child(l)
		lamps.append(l)
	if style in ["fireflies", "passing_lights", "kite", "leaf_shade", "water"]:
		amb = Control.new()
		amb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		amb.set_anchors_preset(Control.PRESET_FULL_RECT)
		if style not in ["kite", "leaf_shade", "water"]:       # lights add; the kite, the leaf shadows and the water glints are drawn normally (shadows darken)
			var cm2 := CanvasItemMaterial.new()
			cm2.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
			amb.material = cm2
		amb.draw.connect(_draw_ambient)
		add_child(amb)
		_init_items()
	resized.connect(_layout)
	_layout()

func _init_items() -> void:
	match style:
		"fireflies":
			for i in range(30):
				_items.append({"p": Vector2(_rng.randf_range(0.05, 0.95), _rng.randf_range(0.10, 0.62)), "ph": _rng.randf() * TAU, "sp": _rng.randf_range(0.4, 1.0), "r": _rng.randf_range(0.7, 1.4)})
		"passing_lights":
			for i in range(18):
				_items.append({"left": i % 2 == 0, "y": _rng.randf_range(0.10, 0.34), "x": _rng.randf(), "sp": _rng.randf_range(0.12, 0.35), "w": _rng.randf_range(0.01, 0.03)})
		"water":
			# one soft reflection of the dawn: five feathered ellipses, a radial fade made once
			var g := Gradient.new()
			g.set_color(0, Color(1, 1, 1, 1))
			g.set_color(1, Color(1, 1, 1, 0))
			_glint = GradientTexture2D.new()
			_glint.gradient = g
			_glint.fill = GradientTexture2D.FILL_RADIAL
			_glint.fill_from = Vector2(0.5, 0.5)
			_glint.fill_to = Vector2(1.0, 0.5)
			_glint.width = 128
			_glint.height = 128
		"leaf_shade":
			# soft leaf shadows on the plaster wall: clusters of leaves on a short stem, each sways a little on its own slow period.
			# Every leaf stays between the top of the picture and WALL_BOTTOM (above the table's far edge) and outside the arch opening.
			for c in LEAF_CLUSTERS:
				for k in range(int(c[3])):
					var a: float = c[2] + (k - (int(c[3]) - 1) * 0.5) * 0.55 + _rng.randf_range(-0.12, 0.12)
					_items.append({"c": Vector2(c[0], c[1]), "a": a, "len": _rng.randf_range(0.055, 0.085), "ph": _rng.randf() * TAU,
						"per": _rng.randf_range(7.0, 12.0), "stem": _rng.randf_range(0.0, 0.035)})
			# two or three petals drifting slowly down the wall, each on its own long period
			for i in range(3):
				_petals.append({"x0": [0.455, 0.545, 0.07][i], "per": [38.0, 46.0, 52.0][i], "off": [0.0, 0.45, 0.2][i], "ph": i * 2.1, "sz": [1.0, 0.85, 0.9][i]})

## A new table picture (same painting at another resolution).
func set_texture(tex: Texture2D) -> void:
	tex_rect.texture = tex
	img_size = Vector2(tex.get_width(), tex.get_height())
	(rail.texture as AtlasTexture).atlas = tex
	(rail.texture as AtlasTexture).region = Rect2(0, img_size.y - 6.0, img_size.x, 6.0)
	_layout()

## Backdrop pixel (normalised 0..1) to screen position under the cover-crop.
## Cover crop with the bottom aligned (so the near rail stays under the hand): the picture is at least `zoom` screen heights
## tall (theme.json backdrop.zoom), optionally panned up by `pan` design units.
func geometry() -> Array:
	var vs := size
	var bd: Dictionary = gt.data["backdrop"]
	var u := vs.y / 1080.0
	var s := maxf(vs.x / img_size.x, vs.y * float(bd.get("zoom", 1.0)) / img_size.y)
	var pan := float(bd.get("pan", 0.0)) * u
	var h := img_size.y * s
	var top := minf(vs.y - h, 0.0) - pan
	# backdrop.rail_pin: on a wide window the cover crop lifts the far edge of the table (the horizon with it); keep it at that
	# many design units from the top by letting the picture sink, as far as the picture's own top allows (the bottom is quiet foreground)
	var pin := float(bd.get("rail_pin", 0.0)) * u
	if pin > 0.0:
		var rail_y := top + float(gt.data.get("table_far", 0.5)) * h
		if rail_y < pin:
			top = minf(top + (pin - rail_y), 0.0)
	return [s, Vector2((vs.x - img_size.x * s) * 0.5, top), pan]

func to_screen(n: Vector2) -> Vector2:
	var g := geometry()
	return (g[1] as Vector2) + n * img_size * float(g[0])

func _layout() -> void:
	var g := geometry()
	tex_rect.position = g[1]
	tex_rect.size = img_size * float(g[0])
	rail.visible = float(g[2]) > 0.5
	if rail.visible:
		var bottom: float = tex_rect.position.y + tex_rect.size.y
		rail.position = Vector2(tex_rect.position.x, bottom - 1.0)
		rail.size = Vector2(tex_rect.size.x, size.y - bottom + 2.0)
	for i in lamps.size():
		var d: Array = lamp_defs[i]
		var p := to_screen(Vector2(d[0], d[1]))
		var r: float = 120.0 * d[2] * (size.y / 1080.0) + 40.0
		lamps[i].position = p - Vector2(r, r)
		lamps[i].size = Vector2(r, r) * 2.0
	if amb:
		amb.queue_redraw()

func _process(dt: float) -> void:
	_t += dt
	var f := 0.9 + 0.1 * sin(_t * 7.3) * sin(_t * 3.1 + 1.0) + 0.04 * sin(_t * 17.0)
	for i in lamps.size():
		var k: float = lamp_defs[i][2]
		lamps[i].modulate = Color(1, 1, 1, (0.55 * f) * k)
	if mat and lamps.size() > 0:
		mat.set_shader_parameter("flicker", 0.92 + 0.08 * f)
	if amb:
		amb.queue_redraw()

func _px() -> float:
	return size.y / 1080.0

func _draw_ambient() -> void:
	match style:
		"fireflies":
			_draw_fireflies()
		"passing_lights":
			_draw_lights()
		"kite":
			_draw_kite()
		"leaf_shade":
			_draw_leaves()
		"water":
			_draw_water()

func _glow(c: Vector2, r: float, col: Color) -> void:
	amb.draw_circle(c, r, Color(col, col.a * 0.18))
	amb.draw_circle(c, r * 0.6, Color(col, col.a * 0.35))
	amb.draw_circle(c, r * 0.28, Color(col, col.a))

func _draw_fireflies() -> void:
	var k := _px()
	for it in _items:
		var a: float = 0.5 + 0.5 * sin(_t * it["sp"] * 1.6 + it["ph"])
		var drift := Vector2(sin(_t * 0.23 * it["sp"] + it["ph"]) * 0.012, cos(_t * 0.31 * it["sp"] + it["ph"] * 2.0) * 0.008)
		var c := to_screen(it["p"] + drift)
		_glow(c, 9.0 * k * it["r"], Color(1.0, 0.93, 0.55, 0.7 * a * a))
	# moonlight on the water: short bright strokes that breathe
	for i in range(9):
		var u := float(i) / 8.0
		var y := lerpf(0.40, 0.47, fmod(u * 3.7, 1.0))
		var x := 0.5 + (u - 0.5) * 0.35 + 0.01 * sin(_t * 0.7 + i)
		var c2 := to_screen(Vector2(x, y))
		var a2 := 0.10 + 0.10 * sin(_t * 1.3 + i * 1.9)
		amb.draw_line(c2 - Vector2(34, 0) * k, c2 + Vector2(34, 0) * k, Color(0.8, 0.9, 1.0, maxf(a2, 0.0)), 2.0 * k)

func _draw_lights() -> void:
	var k := _px()
	for it in _items:
		var x0 := 0.04 if it["left"] else 0.72
		var u := fposmod(it["x"] + _t * it["sp"] * 0.1, 1.0)
		var x: float = x0 + 0.25 * (1.0 - u)    # lights slide towards the rear of the carriage
		var y: float = it["y"] + 0.012 * sin(_t * 0.9 + it["x"] * 20.0)   # the carriage sways a little
		var c := to_screen(Vector2(x, y))
		var edge := smoothstep(0.0, 0.1, u) * smoothstep(1.0, 0.9, u)
		var w: float = it["w"] * size.y * 1.4
		amb.draw_line(c, c + Vector2(w * 3.0, 0), Color(1.0, 0.8, 0.4, 0.14 * edge), 3.0 * k)
		_glow(c, 5.0 * k, Color(1.0, 0.85, 0.5, 0.6 * edge))

func _draw_kite() -> void:
	var k := _px()
	if k < 0.05:      # not laid out yet: every point would land on the same spot (an invalid polygon)
		return
	var sw := sin((_t / 5.2) * PI)     # there in 5.2 s, back in 5.2 s
	var pivot := to_screen(Vector2(1.02, 0.52))
	var base := to_screen(Vector2(0.80, 0.33))
	var tip := base + Vector2(-34.0 * sw, -13.0 * sw) * k
	var xf := Transform2D(deg_to_rad(-9.0) * sw, tip)
	var poly := PackedVector2Array()
	for p in [Vector2(0, -44), Vector2(30, 0), Vector2(0, 62), Vector2(-30, 0)]:
		poly.append(xf * (p * k))
	var mid := (tip + pivot) * 0.5 + Vector2(0, 26.0 * k)
	var line := PackedVector2Array()
	for i in range(13):
		var u := i / 12.0
		line.append(tip.lerp(mid, u).lerp(mid.lerp(pivot, u), u))
	amb.draw_polyline(line, Color(0.12, 0.2, 0.45, 0.75), 1.6 * k, true)
	amb.draw_colored_polygon(poly, Color("#ffe049"))
	amb.draw_polyline(poly + PackedVector2Array([poly[0]]), Color("#d9a316"), 2.0 * k, true)
	amb.draw_line(poly[0], poly[2], Color("#d9a316"), 1.6 * k, true)
	amb.draw_line(poly[1], poly[3], Color("#d9a316"), 1.6 * k, true)
	var prev := poly[2]
	for i in range(3):
		var sl := sin(((_t - 0.07 * (i + 1)) / 5.2) * PI)
		var tp := base + Vector2(-34.0 * sl + sin(_t * 1.4 + i) * 5.0, -13.0 * sl + 62.0 + 26.0 * (i + 1)) * k
		amb.draw_line(prev, tp, Color("#3364be"), 1.6 * k, true)
		var bw := 7.0 * k
		amb.draw_colored_polygon(PackedVector2Array([tp, tp + Vector2(-bw, -bw * 0.7), tp + Vector2(-bw, bw * 0.7)]), Color("#bd2430"))
		amb.draw_colored_polygon(PackedVector2Array([tp, tp + Vector2(bw, -bw * 0.7), tp + Vector2(bw, bw * 0.7)]), Color("#bd2430"))
		prev = tp

## The reflection of the first light (design/theme_sixth.md): five horizontal feathered ellipses under the gap in the hills,
## each drifting a little sideways and breathing on a 12 s period, one after another. Offsets and sizes are in pixels of a 1664 wide
## picture; the origin is the gap in the hills of this painting (the picture's x 0.659, y 0.300). Quiet mode freezes it at t = 0.
const WATER_ORIGIN := Vector2(0.659, 0.300)
const WATER_OFFSETS := [Vector2(-6, 0), Vector2(12, 11), Vector2(-15, 21), Vector2(4, 34), Vector2(-9, 48)]
const WATER_WIDTHS := [34.0, 52.0, 70.0, 92.0, 116.0]

func _draw_water() -> void:
	if _glint == null or size.y < 10.0:
		return
	var g := geometry()
	var k: float = float(g[0]) * img_size.x / 1664.0        # screen pixels per pixel of the 1664 wide design picture
	var t_ms := 0.0 if quiet else _t * 1000.0
	var rail_y: float = (g[1] as Vector2).y + float(gt.data.get("table_far", 0.45)) * img_size.y * float(g[0])
	for i in range(5):
		var p := TAU * (t_ms / 12000.0 + i / 5.0)
		var o: Vector2 = WATER_OFFSETS[i]
		var c := to_screen(WATER_ORIGIN) + Vector2(o.x + 5.0 * sin(p), o.y) * k
		var w: float = WATER_WIDTHS[i] * k
		var h := 3.0 * k
		var a := 0.13 + 0.07 * cos(p)
		if c.y + h > rail_y - 18.0 * _px():          # never within 18 pixels of the rail
			continue
		amb.draw_texture_rect(_glint, Rect2(c - Vector2(w, h) * 0.5, Vector2(w, h)), false, Color(1.0, 0.796, 0.6, a))

func _draw_leaves() -> void:
	var k := _px()
	if k < 0.05:
		return
	for it in _items:
		var sw := sin(_t * TAU / it["per"] + it["ph"])
		var ang: float = it["a"] + 0.10 * sw
		var base: Vector2 = it["c"] + Vector2(0.004 * sin(_t * TAU / (it["per"] * 1.7) + it["ph"]), 0.003 * sw)
		var l: float = it["len"]
		var stem: float = it["stem"]
		var root := base + Vector2(cos(ang), sin(ang)) * stem
		# a leaf: pointed, widest at a third of its length; three passes make the edge soft
		for pass_i in range(3):
			var grow := 1.0 + 0.22 * pass_i
			var poly := PackedVector2Array()
			var n := 9
			for i in range(n + 1):
				var u := float(i) / n
				poly.append(Vector2(u * l * grow, -sin(PI * pow(u, 0.75)) * l * 0.30 * grow))
			for i in range(n, -1, -1):
				var u2 := float(i) / n
				poly.append(Vector2(u2 * l * grow, sin(PI * pow(u2, 0.75)) * l * 0.30 * grow))
			var pts := PackedVector2Array()
			var cs := cos(ang)
			var sn := sin(ang)
			var ok := true
			for p in poly:
				var uv := root + Vector2(p.x * cs - p.y * sn, p.x * sn + p.y * cs) * Vector2(1.0, img_size.x / img_size.y)    # lengths are in picture widths: the y part is scaled so leaves are not squashed
				if uv.y > WALL_BOTTOM:
					ok = false
				pts.append(to_screen(uv))
			if not ok:
				continue
			amb.draw_colored_polygon(pts, Color(0.24, 0.13, 0.04, [0.050, 0.036, 0.024][pass_i]))
	# petals: pale, slow, above the table
	for pt in _petals:
		var u := fposmod(_t / pt["per"] + pt["off"], 1.0)
		var y := lerpf(0.03, WALL_BOTTOM - 0.03, u)
		var x: float = pt["x0"] + 0.02 * sin(u * TAU * 1.3 + pt["ph"]) + 0.02 * u
		var fade := smoothstep(0.0, 0.08, u) * smoothstep(1.0, 0.88, u)
		var c := to_screen(Vector2(x, y))
		var r: float = 16.0 * k * pt["sz"]
		var rot: float = _t * 0.35 + pt["ph"]
		var turn := 0.35 + 0.65 * absf(cos(_t * 0.7 + pt["ph"]))     # the petal turns edge-on now and then
		var poly2 := PackedVector2Array()
		for i in range(16):
			var a2 := TAU * i / 16.0
			var v := Vector2(cos(a2) * r * 1.25, sin(a2) * r * turn)
			# a small notch at the tip of the petal
			if i == 0:
				v.x -= r * 0.25
			poly2.append(c + v.rotated(rot))
		amb.draw_colored_polygon(poly2, Color(0.2, 0.12, 0.04, 0.10 * fade))
		var inner := PackedVector2Array()
		for q in poly2:
			inner.append(c + (q - c) * 0.82 - Vector2(0.6, 1.0) * k)
		amb.draw_colored_polygon(inner, Color(1.0, 0.98, 0.92, 0.88 * fade))
