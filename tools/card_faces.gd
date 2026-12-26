class_name CardFaces
extends Control
## Draws one card face at 1024x1496 from vector pips, gtheme fonts and court pictures.
## It lives inside a SubViewport; build_all() renders all 32 faces once per gtheme.

const W := 1024
const H := 1496
const U := 5.12                       # design unit (card is 200 x 292 units) -> pixels
const RANKS := ["7", "8", "9", "10", "J", "Q", "K", "A"]
const SUITS := ["s", "h", "d", "c"]
const WIN := Rect2(42, 14, 116, 264)  # court picture window, in units

var gtheme: GameTheme
var card := "Js"
var _court_nodes := {}
var _court_box := {}

static func all_cards() -> Array[String]:
	var out: Array[String] = []
	for s in SUITS:
		for r in RANKS:
			out.append(r + s)
	return out

var mark_dy := 0.0          # the larger-indices variant lowers the mark under the corner pip (tools/large_indices.gd)

static func rank_of(c: String) -> String:
	return c.substr(0, c.length() - 1)

static func suit_of(c: String) -> String:
	return c.substr(c.length() - 1)

static func is_high(c: String) -> bool:
	var r := rank_of(c)
	return r == "J" or r == "9"

func setup(t: GameTheme) -> void:
	gtheme = t
	custom_minimum_size = Vector2(W, H)
	size = Vector2(W, H)
	clip_contents = true
	for r in ["J", "Q", "K"]:
		var ov: Array = gtheme.data.get("crops", {}).get(r, [])
		_court_box[r] = Rect2i(ov[0], ov[1], ov[2], ov[3]) if ov.size() == 4 else _bbox(gtheme.court_tex[r].get_image())
		var win := Control.new()
		win.clip_contents = true
		win.position = WIN.position * U
		win.size = WIN.size * U
		win.visible = false
		add_child(win)
		var tr := TextureRect.new()
		tr.texture = gtheme.court_tex[r]
		tr.stretch_mode = TextureRect.STRETCH_SCALE
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		var bb: Rect2i = _court_box[r]
		# fill the window: cover the figure's box, but never cut more than a sliver off the figure itself
		var sw: float = win.size.x / bb.size.x
		var sh: float = win.size.y / bb.size.y
		var sc: float = minf(maxf(sw, sh), minf(sw, sh) * 1.18)
		tr.size = Vector2(gtheme.court_tex[r].get_width(), gtheme.court_tex[r].get_height()) * sc
		var centre := Vector2(bb.position) + Vector2(bb.size) * 0.5
		tr.position = win.size * 0.5 - centre * sc
		if r in gtheme.data.get("busts", []):
			# a bust ends in a straight cut: scale it to the window and stand it on the lower edge
			sc = maxf(sw, sh * 0.9)
			tr.size = Vector2(gtheme.court_tex[r].get_width(), gtheme.court_tex[r].get_height()) * sc
			tr.position = Vector2(win.size.x * 0.5 - centre.x * sc, win.size.y + 4.0 - bb.end.y * sc)
		var mat := ShaderMaterial.new()
		var sh2 := Shader.new()
		match String(gtheme.data.get("court_blend", "mul")):
			"mix":
				sh2.code = "shader_type canvas_item;\nvoid fragment(){ COLOR = texture(TEXTURE, UV); }\n"
			_:
				sh2.code = "shader_type canvas_item;\nrender_mode blend_mul;\nvoid fragment(){ COLOR = texture(TEXTURE, UV); }\n"
		mat.shader = sh2
		tr.material = mat
		win.add_child(tr)
		_court_nodes[r] = win

func _bbox(img: Image) -> Rect2i:
	var bg := img.get_pixel(3, 3)
	var x0 := img.get_width()
	var y0 := img.get_height()
	var x1 := 0
	var y1 := 0
	for y in range(0, img.get_height(), 4):
		for x in range(0, img.get_width(), 4):
			var c := img.get_pixel(x, y)
			if absf(c.r - bg.r) + absf(c.g - bg.g) + absf(c.b - bg.b) > 0.3:
				x0 = mini(x0, x)
				x1 = maxi(x1, x)
				y0 = mini(y0, y)
				y1 = maxi(y1, y)
	var pad := 12
	return Rect2i(x0 - pad, y0 - pad, x1 - x0 + 2 * pad, y1 - y0 + 2 * pad)

func show_card(c: String) -> void:
	card = c
	for r in _court_nodes:
		_court_nodes[r].visible = (rank_of(c) == r)
	queue_redraw()

# --- drawing ---------------------------------------------------------------

func _pip(suit: String, centre: Vector2, size: float, flip := false, colour := Color.BLACK, outline := Color(0, 0, 0, 0)) -> void:
	var poly := SvgPath.suit_polygon(suit)
	var out := PackedVector2Array()
	out.resize(poly.size())
	var k := size / 100.0
	for i in poly.size():
		var p := (poly[i] - Vector2(50, 50)) * k
		if flip:
			p = -p
		out[i] = centre + p
	draw_colored_polygon(out, colour)
	if outline.a > 0.0:
		var closed := out.duplicate()
		closed.append(out[0])
		draw_polyline(closed, outline, 0.9, true)

## Largest font size up to `size` at which the rank stays inside `width` units, so it never runs off the card.
static func _fit(f: Font, text: String, size: int, width: float) -> int:
	while size > 20 and f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x > width:
		size -= 1
	return size

func _index(c: String, col: Color) -> void:
	var r := rank_of(c)
	var s := suit_of(c)
	var f := gtheme.display_font
	var fs := _fit(f, r, 50, 34.0)
	var sp := Vector2(22, 44)
	draw_string(f, Vector2(sp.x - 30, sp.y), r, HORIZONTAL_ALIGNMENT_CENTER, 60, fs, col)
	_pip(s, Vector2(22, 66), 25, false, col)

func _draw() -> void:
	if gtheme == null:
		return
	var c := card
	if c.begins_with("marker_"):
		_draw_marker(c.substr(7))
		return
	var r := rank_of(c)
	var s := suit_of(c)
	var red := s == "h" or s == "d"
	var col: Color = gtheme.col("red") if red else gtheme.col("black")
	var gold: Color = gtheme.col("gold")
	var paper: Color = gtheme.col("paper")
	draw_set_transform_matrix(Transform2D(0, Vector2(U, U), 0, Vector2.ZERO))
	# paper, with a very soft warm vignette so the card does not look flat
	draw_rect(Rect2(0, 0, 200, 292), paper)
	for i in range(8):
		var a := 0.018 * (8 - i)
		draw_rect(Rect2(i * 1.2, i * 1.2, 200 - i * 2.4, 292 - i * 2.4), Color(0.45, 0.3, 0.1, a), false, 2.4)
	var high := is_high(c)
	var gilt: bool = gtheme.data.get("gilt", true)       # false: high cards get no gilt frame, only the theme's own mark
	if high and gilt:
		_draw_gilt(r)
	# body
	if r == "7" or r == "8" or r == "9" or r == "10":
		var L := 62.0
		var R := 138.0
		var M := 100.0
		var pts: Array
		match r:
			"7": pts = [[L, 70], [R, 70], [L, 146], [R, 146], [L, 222], [R, 222], [M, 108]]
			"8": pts = [[L, 70], [R, 70], [L, 146], [R, 146], [L, 222], [R, 222], [M, 108], [M, 184]]
			"9": pts = [[L, 64], [R, 64], [L, 119], [R, 119], [L, 173], [R, 173], [L, 228], [R, 228], [M, 146]]
			_: pts = [[L, 64], [R, 64], [L, 119], [R, 119], [L, 173], [R, 173], [L, 228], [R, 228], [M, 91], [M, 201]]
		for p in pts:
			_pip(s, Vector2(p[0], p[1]), 40.0, p[1] > 150, col, gold if (high and gilt) else Color(0, 0, 0, 0))
	elif r == "A":
		match String(gtheme.data.get("ace", "ring")):
			"diamond":
				draw_colored_polygon(PackedVector2Array([Vector2(100, 48), Vector2(167, 140), Vector2(100, 244), Vector2(33, 140)]), Color(gold, 0.18))
				draw_polyline(PackedVector2Array([Vector2(100, 48), Vector2(167, 140), Vector2(100, 244), Vector2(33, 140), Vector2(100, 48)]), gold, 4.0, true)
				draw_dashed_line(Vector2(100, 60), Vector2(160, 140), gold, 2.0, 5.0)
				draw_dashed_line(Vector2(160, 140), Vector2(100, 232), gold, 2.0, 5.0)
				draw_dashed_line(Vector2(100, 232), Vector2(40, 140), gold, 2.0, 5.0)
				draw_dashed_line(Vector2(40, 140), Vector2(100, 60), gold, 2.0, 5.0)
			"wreath":
				_wreath(Vector2(100, 146), gold)
			"shells":
				_shells(Vector2(100, 146), gold, paper)
			_:
				draw_arc(Vector2(100, 146), 66, 0, TAU, 96, gold, 3.0, true)
				var ring := 58.0
				for i in range(48):
					var a := TAU * i / 48.0
					draw_circle(Vector2(100, 146) + Vector2(cos(a), sin(a)) * ring, 1.5, gold)
		_pip(s, Vector2(100, 146), 80.0, false, col)
	else:
		# court picture sits in its window (child nodes draw it on top later); frame and corner pips here
		pass
	_index(c, col)
	_high_mark(r)
	draw_set_transform_matrix(Transform2D(0, Vector2(U, U), 0, Vector2.ZERO) * Transform2D(PI, Vector2(200, 292)))
	_index(c, col)
	_high_mark(r)
	if r == "J" or r == "Q" or r == "K":
		draw_set_transform_matrix(Transform2D(0, Vector2(U, U), 0, Vector2.ZERO))
		# frame, small suit pips in the window corners
		draw_rect(WIN, gold, false, 3.2 if r == "J" else 2.4)
		_pip(s, Vector2(WIN.position.x + 14, WIN.position.y + 16), 17, false, col)
		_pip(s, Vector2(WIN.end.x - 14, WIN.end.y - 16), 17, true, col)

## A quadratic Bezier, sampled.
static func _quad(a: Vector2, c: Vector2, b: Vector2, n := 10) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(n + 1):
		var u := float(i) / n
		out.append(a.lerp(c, u).lerp(c.lerp(b, u), u))
	return out

## Twelve crescents, 30 degrees apart, that join into a scalloped wreath around the ace's suit.
func _wreath(centre: Vector2, col: Color) -> void:
	var outer := _quad(Vector2(-16, -57), Vector2(0, -88), Vector2(16, -57))
	var inner := _quad(Vector2(16, -57), Vector2(0, -67), Vector2(-16, -57))
	var shape := PackedVector2Array()
	shape.append_array(outer)
	shape.append_array(inner.slice(1))
	for i in range(12):
		var xf := Transform2D(TAU * i / 12.0, centre)
		var pts := PackedVector2Array()
		for p in shape:
			pts.append(xf * p)
		draw_colored_polygon(pts, col)

## Eight pierced shell fans, 45 degrees apart (design/mock.html): an outer fan with a smaller one cut out of it.
func _shells(centre: Vector2, col: Color, hole: Color) -> void:
	var outer := _quad(Vector2(-16, -57), Vector2(0, -88), Vector2(16, -57))
	outer.append(Vector2(0, -49))
	var inner := _quad(Vector2(-9, -59), Vector2(0, -74), Vector2(9, -59))
	inner.append(Vector2(0, -54))
	for i in range(8):
		var xf := Transform2D(TAU * i / 8.0, centre)
		var a := PackedVector2Array()
		var b := PackedVector2Array()
		for p in outer:
			a.append(xf * p)
		for p in inner:
			b.append(xf * p)
		draw_colored_polygon(a, col)
		draw_colored_polygon(b, hole)

func _high_mark(r: String) -> void:
	if r != "J" and r != "9":
		return
	var mk := String(gtheme.data.get("high_mark", ""))
	var gold: Color = gtheme.col("gold")
	if mk == "fold":
		draw_colored_polygon(PackedVector2Array([Vector2(10, 77), Vector2(21, 81), Vector2(32, 77), Vector2(21, 89)]), Color("#3364be"))
		draw_colored_polygon(PackedVector2Array([Vector2(21, 81), Vector2(32, 77), Vector2(21, 89)]), Color("#ffb629"))
	elif mk == "leaf":
		# a small glazed leaf under the index (J and 9 are the high cards); the same shape, lowered, as in design/mock.html
		var dy := mark_dy
		var pts := _quad(Vector2(11, 97 + dy), Vector2(12, 84 + dy), Vector2(31, 85 + dy))
		pts.append_array(_quad(Vector2(31, 85 + dy), Vector2(30, 98 + dy), Vector2(11, 97 + dy)).slice(1))
		draw_colored_polygon(pts, gold)
	elif mk == "shell":
		# one solid shell fan under the index of the J and the 9, below the corner pip (lowered with the larger indices)
		var d := 8.0 + mark_dy
		var fan := _quad(Vector2(10, 77 + d), Vector2(22, 68 + d), Vector2(34, 77 + d))
		fan.append(Vector2(22, 90 + d))
		draw_colored_polygon(fan, gold)

func _draw_gilt(r: String) -> void:
	var gold: Color = gtheme.col("gold")
	var bright := gold.lightened(0.35)
	# double gilt frame near the edge
	draw_rect(Rect2(6, 6, 188, 280), gold, false, 2.4)
	draw_rect(Rect2(9.5, 9.5, 181, 273), Color(bright, 0.9), false, 0.9)
	for corner in [Vector2(6, 6), Vector2(194, 6), Vector2(6, 286), Vector2(194, 286)]:
		var d := PackedVector2Array([corner + Vector2(0, -4.5), corner + Vector2(4.5, 0), corner + Vector2(0, 4.5), corner + Vector2(-4.5, 0)])
		draw_colored_polygon(d, bright)
	# a small jewel between index and picture for the high cards
	if String(gtheme.data.get("high_mark", "")) != "":
		return
	var jy := 92.0 if r != "9" else 92.0
	var jewel := PackedVector2Array([Vector2(22, jy - 7), Vector2(28, jy), Vector2(22, jy + 7), Vector2(16, jy)])
	draw_colored_polygon(jewel, bright)
	draw_polyline(PackedVector2Array([jewel[0], jewel[1], jewel[2], jewel[3], jewel[0]]), gold.darkened(0.3), 0.8, true)
	var jy2 := 292.0 - jy
	var jewel2 := PackedVector2Array([Vector2(178, jy2 - 7), Vector2(184, jy2), Vector2(178, jy2 + 7), Vector2(172, jy2)])
	draw_colored_polygon(jewel2, bright)
	draw_polyline(PackedVector2Array([jewel2[0], jewel2[1], jewel2[2], jewel2[3], jewel2[0]]), gold.darkened(0.3), 0.8, true)

func _draw_marker(kind: String) -> void:
	var gold: Color = gtheme.col("gold")
	draw_set_transform_matrix(Transform2D(0, Vector2(U, U), 0, Vector2.ZERO))
	draw_rect(Rect2(0, 0, 200, 292), gtheme.col("paper"))
	_draw_gilt("J")
	draw_arc(Vector2(100, 146), 80, 0, TAU, 96, Color(gold, 0.55), 2.5, true)
	var col: Color = gtheme.col("black")
	if kind == "h" or kind == "d":
		col = gtheme.col("red")
	var c0 := Vector2(100, 146)
	if kind.length() == 1:
		_pip(kind, c0, 120.0, false, col, gold)
	elif kind == "joker":
		# no trump: a bold star
		var pts := PackedVector2Array()
		for i in range(10):
			var rr := 62.0 if i % 2 == 0 else 26.0
			var a := -PI * 0.5 + TAU * i / 10.0
			pts.append(c0 + Vector2(cos(a), sin(a)) * rr)
		draw_colored_polygon(pts, gold)
		draw_polyline(pts + PackedVector2Array([pts[0]]), col, 2.5, true)
	else:
		# reverse: two arrows turning round, low cards win
		for k in range(2):
			var sg := 1.0 if k == 0 else -1.0
			var base := c0 + Vector2(0, -26.0 * sg)
			draw_line(base + Vector2(-44.0 * sg, 0), base + Vector2(34.0 * sg, 0), col, 11.0, true)
			draw_colored_polygon(PackedVector2Array([base + Vector2(54.0 * sg, 0), base + Vector2(26.0 * sg, -24), base + Vector2(26.0 * sg, 24)]), col)

# --- batch -----------------------------------------------------------------

## (unused at run time; see tools/bake_faces.gd)
static func build_all(host: Node, t: GameTheme, progress: Callable = Callable()) -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(W * 2, H * 2)
	vp.transparent_bg = false
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var canvas := CardFaces.new()
	vp.add_child(canvas)
	host.add_child(vp)
	canvas.scale = Vector2(2, 2)
	canvas.setup(t)
	var cards := all_cards()
	for k in ["s", "h", "d", "c", "joker", "reverse"]:
		cards.append("marker_" + k)
	var i := 0
	for c in cards:
		canvas.show_card(c)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var img := vp.get_texture().get_image()
		img.convert(Image.FORMAT_RGB8)
		img.resize(W, H, Image.INTERPOLATE_LANCZOS)
		t.faces[c] = GameTheme.make_texture(img)
		i += 1
		if progress.is_valid():
			progress.call(float(i) / cards.size())
	vp.queue_free()
	t.release_courts()
