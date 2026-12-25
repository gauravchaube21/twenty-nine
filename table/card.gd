class_name Card3D
extends Node3D
## One physical card: a thin rounded mesh with thickness, bend, edge colour and a moving sheen.
## The card faces +Z in its own space. Its contact shadow is a separate quad owned by the board.

const CW := 1.3
const CH := 1.9
const THICK := 0.022
const RADIUS := 0.11
static var _shader: Shader
static var _shader_fade: Shader
static var _mesh_cache: ArrayMesh

var id := ""            # "Jh" etc; "" for an unknown (face-down) card
var face_up := false
var seat_owner := -1
var mi: MeshInstance3D
var mats: Array[ShaderMaterial] = []
var fmats: Array[ShaderMaterial] = []   # the same three materials with transparency, built the first time the card fades
var alpha := 1.0
var _fading := false
var shadow: MeshInstance3D
var home_scale := 1.0
var order := 0
var _bend := Vector2.ZERO
var _prev_pos := Vector3.ZERO
var _vel := Vector3.ZERO
var flight := false
var hand_space := false   # drawn big in front of the camera, no table shadow
var hand_dim := 0.0
var hand_glow := 0.0

static func _build_mesh() -> ArrayMesh:
	if _mesh_cache:
		return _mesh_cache
	var hw := CW * 0.5
	var hh := CH * 0.5
	var corner_rows := 7
	var ys := PackedFloat32Array()
	var xs := PackedFloat32Array()   # half width at each row
	# rows from bottom to top; corner arcs get dense rows, the middle gets a few
	var rows: Array[float] = []
	for i in range(corner_rows + 1):
		rows.append(-hh + RADIUS * float(i) / corner_rows)
	for i in range(1, 9):
		rows.append(-hh + RADIUS + (CH - 2.0 * RADIUS) * i / 9.0)
	for i in range(corner_rows + 1):
		rows.append(hh - RADIUS + RADIUS * float(i) / corner_rows)
	for y in rows:
		var d := 0.0
		if y < -hh + RADIUS:
			var dy := (-hh + RADIUS) - y
			d = RADIUS - sqrt(maxf(RADIUS * RADIUS - dy * dy, 0.0))
		elif y > hh - RADIUS:
			var dy2 := y - (hh - RADIUS)
			d = RADIUS - sqrt(maxf(RADIUS * RADIUS - dy2 * dy2, 0.0))
		ys.append(y)
		xs.append(hw - d)
	var n := ys.size()
	var mesh := ArrayMesh.new()
	var t := THICK * 0.5
	for surf in range(3):
		var vs := PackedVector3Array()
		var uvs := PackedVector2Array()
		var ns := PackedVector3Array()
		var idx := PackedInt32Array()
		if surf < 2:
			var z := t if surf == 0 else -t
			for i in range(n):
				for k in range(3):
					var x := xs[i] * (k - 1)
					vs.append(Vector3(x, ys[i], z))
					var u := (x + hw) / CW
					if surf == 1:
						u = 1.0 - u    # back mirrored so the picture reads correctly
					uvs.append(Vector2(u, 1.0 - (ys[i] + hh) / CH))
					ns.append(Vector3(0, 0, 1.0 if surf == 0 else -1.0))
			for i in range(n - 1):
				for k in range(2):
					var a := i * 3 + k
					var b := a + 1
					var c := a + 3
					var d2 := c + 1
					if surf == 0:
						idx.append_array([a, b, d2, a, d2, c])
					else:
						idx.append_array([a, d2, b, a, c, d2])
		else:
			# edge: perimeter loop, left side up, top, right side down, bottom
			var loop: Array[Vector2] = []
			for i in range(n):
				loop.append(Vector2(-xs[i], ys[i]))
			for i in range(n - 1, -1, -1):
				loop.append(Vector2(xs[i], ys[i]))
			var m := loop.size()
			for i in range(m):
				var p := loop[i]
				var p2 := loop[(i + 1) % m]
				var pp := loop[(i - 1 + m) % m]
				var tan := (p2 - pp).normalized()
				var nrm := Vector3(tan.y, -tan.x, 0.0)
				vs.append(Vector3(p.x, p.y, t))
				vs.append(Vector3(p.x, p.y, -t))
				uvs.append(Vector2(0, 0))
				uvs.append(Vector2(0, 0))
				ns.append(nrm)
				ns.append(nrm)
			for i in range(m):
				var a := i * 2
				var b := ((i + 1) % m) * 2
				idx.append_array([a, a + 1, b, b, a + 1, b + 1])
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = vs
		arr[Mesh.ARRAY_NORMAL] = ns
		arr[Mesh.ARRAY_TEX_UV] = uvs
		arr[Mesh.ARRAY_INDEX] = idx
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	_mesh_cache = mesh
	return mesh

func setup(theme: GameTheme) -> void:
	if _shader == null:
		_shader = load("res://table/card.gdshader")
	mi = MeshInstance3D.new()
	mi.mesh = _build_mesh()
	add_child(mi)
	mats.clear()
	for s in range(3):
		var m := ShaderMaterial.new()
		m.shader = _shader
		m.set_shader_parameter("mode", s)
		m.set_shader_parameter("half_size", Vector2(CW * 0.5, CH * 0.5))
		m.set_shader_parameter("edge_color", theme.col("edge"))
		mi.set_surface_override_material(s, m)
		mats.append(m)
	mats[1].set_shader_parameter("tex", theme.back_tex)
	mats[1].set_shader_parameter("sheen", 0.08)
	mats[1].set_shader_parameter("back_gain", 0.28)
	mats[1].set_shader_parameter("back_edge", theme.col("edge"))
	set_id(id, theme)

func set_id(c: String, theme: GameTheme) -> void:
	id = c
	if c != "" and theme.faces.has(c):
		set_param_face("tex", theme.faces[c])
		set_param_face("foil", 1.0 if FaceBank.is_high(c) else 0.0)
	else:
		set_param_face("tex", theme.back_tex)
		set_param_face("foil", 0.0)

func set_param_face(key: String, v) -> void:
	mats[0].set_shader_parameter(key, v)
	if not fmats.is_empty():
		fmats[0].set_shader_parameter(key, v)

## Dress this card in another theme (face, back and edge). Used by the switching wave.
func retheme(theme: GameTheme) -> void:
	mats[1].set_shader_parameter("tex", theme.back_tex)
	mats[1].set_shader_parameter("back_edge", theme.col("edge"))
	if not fmats.is_empty():
		fmats[1].set_shader_parameter("tex", theme.back_tex)
		fmats[1].set_shader_parameter("back_edge", theme.col("edge"))
	set_param("edge_color", theme.col("edge"))
	set_id(id, theme)

func set_param(key: String, v) -> void:
	for m in mats:
		m.set_shader_parameter(key, v)
	for m in fmats:
		m.set_shader_parameter(key, v)

const PARAMS := ["tex", "edge_color", "bend_y", "bend_x", "twist", "dim", "glow", "foil", "sheen", "reveal_flash", "wave", "back_gain", "half_size", "mode", "back_edge", "back_border"]

## Transparency 1 = the normal opaque materials (fast, correctly sorted); less than 1 switches to the fading copies.
func set_alpha(a: float) -> void:
	alpha = clampf(a, 0.0, 1.0)
	if alpha >= 0.999:
		if _fading:
			for s in range(3):
				mi.set_surface_override_material(s, mats[s])
			_fading = false
		return
	if fmats.is_empty():
		if _shader_fade == null:
			_shader_fade = load("res://table/card_fade.gdshader")
		for s in range(3):
			var m := ShaderMaterial.new()
			m.shader = _shader_fade
			fmats.append(m)
	if not _fading:
		for s in range(3):
			for k in PARAMS:
				fmats[s].set_shader_parameter(k, mats[s].get_shader_parameter(k))
			mi.set_surface_override_material(s, fmats[s])
		_fading = true
	for m in fmats:
		m.set_shader_parameter("alpha", alpha)

func set_bend(by: float, bx := 0.0, tw := 0.0) -> void:
	_bend = Vector2(by, bx)
	set_param("bend_y", by)
	set_param("bend_x", bx)
	set_param("twist", tw)

func set_dim(v: float) -> void:
	hand_dim = v
	set_param("dim", v)

func set_glow(v: float) -> void:
	hand_glow = v
	set_param("glow", v)

## Screen-space quad of the card for picking.
func screen_poly(cam: Camera3D) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for c in [Vector3(-CW * 0.5, -CH * 0.5, 0), Vector3(CW * 0.5, -CH * 0.5, 0), Vector3(CW * 0.5, CH * 0.5, 0), Vector3(-CW * 0.5, CH * 0.5, 0)]:
		pts.append(cam.unproject_position(global_transform * c))
	return pts
