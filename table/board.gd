class_name Board3D
extends Node3D
## The 2.5D table: painted backdrop, a real Camera3D, thin card meshes with weight and shadows,
## hand fans, and every card animation. It knows nothing about rules: the controller feeds it events.
##
## 1.1 layout: everything is placed in "design units" (the spec of design/direction_1_1.md): the safe rectangle is 1080 units
## high and W = unit-scaled width wide, with C = W / 2. `pose_xf` turns a design pose (centre, roll, width, height) into a
## card transform, blending between a card lying on the table plane (m = 0) and a card facing the camera (m = 1) along the
## camera ray through the centre, so the screen position is exactly the design position at every blend.
## The deal and the trick award are blocks: one clock, poses are pure functions of the time in milliseconds.

signal play_requested(id: String)
signal card_selected(id: String)
signal background_tapped
signal illegal_tapped(id: String, why: String)
signal sfx(name: String)
signal sfx_vol(name: String, db: float)
signal reveal_fx(screen_pos: Vector2, suit: String, style: String)
signal burst_fx(screen_pos: Vector2, kind: String)
signal badge_landed(suit: String, mode: String)
signal block_finished

const SEAT_NAMES := ["South", "East", "North", "West"]
const ANCHOR_D := 3.0
const ORDER := ["J", "9", "A", "10", "K", "Q", "8", "7"]
const SUIT_ORDER := ["s", "h", "c", "d"]
const STOCK_POSE := [0.0, 661.0, -4.0, 151.0, 162.0]       # x offset from C, y, roll, w, h
const PACKET_STEP := 235.0
const DEAL_MS := 1200.0
const AWARD_MS := 1160.0
const SPOT_DX := [0.0, 207.0, 0.0, -207.0]                 # trick cross, by seat relative to the local seat (S, E, N, W)
const SPOT_Y := [738.0, 660.0, 582.0, 660.0]
const SPOT_ROLL := [2.0, 5.0, -3.0, -5.0]

var theme: GameTheme
var cam: Camera3D
var anchor: Node3D
var backdrop: Backdrop
var backdrop_layer: CanvasLayer
var cards := {}             # id -> Card3D (true id, for every card dealt this hand)
var pool: Array[Card3D] = []
var all_cards: Array[Card3D] = []
var hands: Array = [[], [], [], []]    # card ids in display order, per seat
var stock: Array[Card3D] = []          # the undealt cards, bottom to top
var sealed_card: Card3D = null         # the trump indicator: hidden, it lives in the contract strip's badge
var marker: Card3D = null
var table_cards: Array[Card3D] = []    # current trick, in play order
var speed := 1.0                       # duration multiplier: calm 1.35, normal 1.0, fast 0.6
var reduced := false                   # reduced motion: spec'd still variants of the deal and the award
var local_seat := 0                    # the seat shown at the bottom (always 0 until there is a multiplayer game)
var can_play := false
var playable := {}
var selected := ""
var hover := ""
var dragging := ""
var drag_start := Vector2.ZERO
var reason_cb: Callable
var _shadow_shader: Shader
var _shadow_quad: QuadMesh
var shadows := {}
var _tweens := {}
var hand_lock := false                  # while true, taps on the hand are ignored (animations in progress)
var badge_px := Vector2(1840, 166)      # screen position of the trump badge (set by the HUD, in view pixels)
var badge_size := 74.0                  # in design units
var queued_id := ""                     # a card tapped while it could not yet be played
var skip_fx := false
var lock_select := false                # a decision is open (bid, trump, double, single hand): taps on the hand lift nothing
var _stock_hidden := false
var switching := false
var played_by := {}       # seat -> card id in the current trick
var rng := RandomNumberGenerator.new()
var ring: MeshInstance3D                # outline of the winning card
var ring_mat: ShaderMaterial
# blocks (deal, award)
var _blk := {}
var block_skipped := false
var debug_step_ms := 0.0                # tools: advance the block clock by a fixed step per rendered frame
var shot_cb: Callable
var _waits: Array = []
var skip_gen := 0

func setup(t: GameTheme) -> void:
	theme = t
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_CANVAS
	e.background_canvas_max_layer = -1
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment = e
	add_child(env)
	var bl := CanvasLayer.new()
	bl.layer = -5
	add_child(bl)
	backdrop_layer = bl
	backdrop = Backdrop.new()
	bl.add_child(backdrop)
	backdrop.setup(theme)
	backdrop.set_anchors_preset(Control.PRESET_TOP_LEFT)
	backdrop.size = view_size()
	cam = Camera3D.new()
	cam.near = 1.0
	cam.far = 40.0
	add_child(cam)
	anchor = Node3D.new()
	cam.add_child(anchor)
	_apply_camera()
	get_viewport().size_changed.connect(_on_resize)
	_make_shadow_assets()
	for i in range(33):
		var c := Card3D.new()
		add_child(c)
		c.setup(theme)
		c.visible = false
		if i < 32:
			pool.append(c)
		all_cards.append(c)
		c.order = i
		var sh := MeshInstance3D.new()
		sh.mesh = _shadow_quad
		var smat := ShaderMaterial.new()
		smat.shader = _shadow_shader
		smat.set_shader_parameter("half_ext", Vector2(Card3D.CW * 0.5, Card3D.CH * 0.5))
		smat.set_shader_parameter("radius", Card3D.RADIUS)
		sh.material_override = smat
		sh.visible = false
		add_child(sh)
		shadows[c] = sh
	marker = all_cards[32]
	_make_ring()

const SHADOW_CODE := "shader_type spatial;\nrender_mode unshaded, cull_disabled, depth_draw_never;\nuniform vec2 quad_size = vec2(1.5, 2.1);\nuniform vec2 half_ext = vec2(0.65, 0.95);\nuniform float radius = 0.11;\nuniform float blur = 0.1;\nuniform float alpha = 0.55;\nvoid fragment() {\n	vec2 p = (UV - 0.5) * quad_size;\n	vec2 q = abs(p) - (half_ext - vec2(radius));\n	float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;\n	float a = 1.0 - smoothstep(-blur, blur * 1.6, d);\n	ALBEDO = vec3(0.07, 0.043, 0.024);\n	ALPHA = a * a * alpha;\n}\n"

## The card's shadow is a soft rounded rectangle on the table: blur 9 + 0.65 x lift and an offset of 5 + 0.62 x lift design units
## (the specification's `shadowBlur` / `shadowOffsetY`), colour #120b06, 40 percent here (the CSS blur spreads the 60 percent of the reference). One material per card (its own parameters).
func _make_shadow_assets() -> void:
	_shadow_quad = QuadMesh.new()
	_shadow_quad.size = Vector2(1, 1)
	_shadow_quad.orientation = PlaneMesh.FACE_Y
	_shadow_shader = Shader.new()
	_shadow_shader.code = SHADOW_CODE

## Places and softens the shadow quad: g = ground point under the card, sc = card scale, yaw about the vertical,
## lift in design units, fade 0..1.
func _set_shadow(sh: MeshInstance3D, g: Vector3, sc: float, scy: float, yaw: float, lift: float, fade: float) -> void:
	var wpx := maxf(flat_card_px(g, sc).x / unit(), 20.0)
	var k := Card3D.CW * sc / wpx                      # world units per design unit across the card
	var blur_d := 9.0 + 0.65 * lift
	var blur := blur_d * Card3D.CW / wpx               # in card-local units
	var m := blur * 2.2 + 0.02
	var qs := Vector2(Card3D.CW + 2.0 * m, Card3D.CH + 2.0 * m)
	var mat: ShaderMaterial = sh.material_override
	mat.set_shader_parameter("quad_size", qs)
	mat.set_shader_parameter("blur", blur)
	mat.set_shader_parameter("alpha", 0.5 * fade)
	var off := (5.0 + 0.62 * lift) * k * 1.35
	sh.global_transform = Transform3D(Basis.from_euler(Vector3(0, yaw, 0)).scaled(Vector3(qs.x * sc, 1.0, qs.y * scy)), g + Vector3(0, 0, off))
	sh.visible = fade > 0.02

## A rounded ink frame with a side-colour rim, slightly larger than a card, that sits under the winning card.
func _make_ring() -> void:
	# card edge -> 5.5 units of ink -> 7 units of side colour (the stroke of the specification sits on a 9 unit ink box)
	var w := 210
	var h := 216
	var img := Image.create(w, h, false, Image.FORMAT_RGB8)
	for y in range(h):
		for x in range(w):
			var dx := absf(x - w * 0.5 + 0.5) - (w * 0.5 - 24.0)
			var dy := absf(y - h * 0.5 + 0.5) - (h * 0.5 - 24.0)
			var d := Vector2(maxf(dx, 0.0), maxf(dy, 0.0)).length() + minf(maxf(dx, dy), 0.0) - 24.0   # signed distance to the outer edge
			var a_ink := clampf(0.5 - d, 0.0, 1.0)                  # inside the outer edge
			var a_col := clampf(0.5 - d, 0.0, 1.0) * clampf(d + 7.5, 0.0, 1.0)   # the outer 7 units
			img.set_pixel(x, y, Color(a_col, a_ink, 0.0))
	var sh := Shader.new()
	sh.code = "shader_type spatial;\nrender_mode unshaded, cull_disabled, depth_draw_always;\nuniform sampler2D mask : filter_linear;\nuniform vec3 ink : source_color = vec3(0.03, 0.1, 0.1);\nuniform vec3 side : source_color = vec3(1.0, 0.85, 0.5);\nvoid fragment() {\n	vec3 m = texture(mask, UV).rgb;\n	if (m.g < 0.02) discard;\n	ALBEDO = mix(ink, side, m.r);\n}\n"
	ring_mat = ShaderMaterial.new()
	ring_mat.shader = sh
	ring_mat.set_shader_parameter("mask", ImageTexture.create_from_image(img))
	var q := QuadMesh.new()
	q.size = Vector2(Card3D.CW, Card3D.CH)
	ring = MeshInstance3D.new()
	ring.mesh = q
	ring.material_override = ring_mat
	ring.visible = false
	add_child(ring)

# --- design space, camera ------------------------------------------------------------

func _apply_camera() -> void:
	var cd: Dictionary = theme.data["camera"]
	var vs := get_viewport().get_visible_rect().size
	var aspect := vs.x / vs.y
	var design: float = cd["design_aspect"]
	var vfov: float = cd["vfov"]
	cam.position = Vector3(cd["pos"][0], cd["pos"][1], cd["pos"][2])
	cam.rotation_degrees = Vector3(-float(cd["pitch"]), 0, 0)
	if aspect >= design:
		cam.keep_aspect = Camera3D.KEEP_WIDTH
		cam.fov = rad_to_deg(2.0 * atan(tan(deg_to_rad(vfov) * 0.5) * design))
	else:
		cam.keep_aspect = Camera3D.KEEP_HEIGHT
		cam.fov = vfov
	anchor.position = Vector3.ZERO

func view_size() -> Vector2:
	return get_viewport().get_visible_rect().size

func safe_rect() -> Rect2:
	return SafeArea.rect(get_viewport(), get_window())

## View pixels per design unit.
func unit() -> float:
	return view_size().y / 1080.0

## Width of the safe rectangle in design units (W of the specification; C = W / 2).
func design_w() -> float:
	return safe_rect().size.x / unit()

func d2px(p: Vector2) -> Vector2:
	return safe_rect().position + p * unit()

func px2d(p: Vector2) -> Vector2:
	return (p - safe_rect().position) / unit()

## Seat as seen from the local seat: 0 = bottom, 1 = right, 2 = top, 3 = left.
func rel_seat(seat: int) -> int:
	return posmod(seat - local_seat, 4)

func half_extent() -> Vector2:
	var vs := view_size()
	var aspect := vs.x / vs.y
	var hh: float
	var hw: float
	if cam.keep_aspect == Camera3D.KEEP_WIDTH:
		hw = ANCHOR_D * tan(deg_to_rad(cam.fov) * 0.5)
		hh = hw / aspect
	else:
		hh = ANCHOR_D * tan(deg_to_rad(cam.fov) * 0.5)
		hw = hh * aspect
	return Vector2(hw, hh)

## Screen pixel -> point in camera-anchor space.
func px_to_anchor(p: Vector2, z_off := 0.0) -> Vector3:
	var vs := view_size()
	var he := half_extent()
	return Vector3((p.x - vs.x * 0.5) / (vs.x * 0.5) * he.x, -(p.y - vs.y * 0.5) / (vs.y * 0.5) * he.y, -ANCHOR_D + z_off)

func px_scale() -> float:
	# world units per screen pixel at the anchor plane
	return half_extent().y / (view_size().y * 0.5)

func anchor_xf(local: Transform3D) -> Transform3D:
	return cam.global_transform * local

var _bd_reloading := false

## The table picture follows the window: the full source width when the window is wider than 2560 real pixels, at most 2560 otherwise.
func _check_backdrop_quality() -> void:
	if _bd_reloading or theme == null:
		return
	var want := theme.wanted_backdrop_width()
	if want == theme.backdrop_w:
		return
	_bd_reloading = true
	var owner_theme := theme
	await theme.reload_backdrop(self, want)
	_bd_reloading = false
	if owner_theme == theme:
		backdrop.set_texture(theme.backdrop)

func _on_resize() -> void:
	_check_backdrop_quality()
	backdrop.size = view_size()
	_apply_camera()
	if _blk.is_empty():
		_finish_tweens()
	relayout(false)
	layout_trick(false)

## Screen point -> point on the plane y = h.
func plane_at_h(p: Vector2, h: float) -> Vector3:
	var o := cam.project_ray_origin(p)
	var n := cam.project_ray_normal(p)
	return o + n * ((h - o.y) / n.y)

func plane_at(p: Vector2) -> Vector3:
	return plane_at_h(p, 0.0)

## Screen size of a face-up card lying flat at `pos` with scale `sc`: the width along the card's horizontal centre line and the height
## along its vertical centre line. (Measuring between opposite corners adds the perspective shift of a card off the middle of the
## screen: left and right cards came out 1.7 to 1 different.)
func flat_card_px(pos: Vector3, sc: float) -> Vector2:
	var hw := Card3D.CW * 0.5 * sc
	var hh := Card3D.CH * 0.5 * sc
	var w := cam.unproject_position(pos + Vector3(hw, 0, 0)).distance_to(cam.unproject_position(pos + Vector3(-hw, 0, 0)))
	var h := cam.unproject_position(pos + Vector3(0, 0, hh)).distance_to(cam.unproject_position(pos + Vector3(0, 0, -hh)))
	return Vector2(w, h)

## Design pose -> card transform. c = centre, roll in degrees (clockwise positive on screen), w/h = size in design units.
## m: 0 = lying on the table (w is the projected width), 1 = facing the camera (h is the height).
## back: 0 face up, 1 face down (turns about the card's long axis). lift raises the card in depth (design units on screen).
## z: depth offset towards the camera when facing it. stack: stacking index on the table.
var _sh := {}

## Like pose_xf, and remembers where the card's shadow falls: on the table under the nominal path point, softer and lower with the lift.
func place(c: Card3D, centre: Vector2, roll: float, w: float, h: float, m: float, back := 0.0, z := 0.0, lift := 0.0, stack := 0) -> void:
	c.global_transform = pose_xf(centre, roll, w, h, m, back, z, lift, stack)
	if lift > 0.0 or m > 0.0:
		c.set_meta("sh", _sh.duplicate())
	elif c.has_meta("sh"):
		c.remove_meta("sh")

func pose_xf(c: Vector2, roll: float, w: float, h: float, m: float, back := 0.0, z := 0.0, lift := 0.0, stack := 0) -> Transform3D:
	var u := unit()
	var px := d2px(c)
	var qf := cam.global_transform.basis.get_rotation_quaternion() * Quaternion(Vector3(0, 0, 1), -deg_to_rad(roll))
	var k := px_scale()
	var lift_px := lift * u
	var g0 := plane_at_h(px, 0.014)
	# lying on the table: the width gives the scale; the length is then scaled so the projected height is exactly h as well
	# (the camera's pitch and the card's place on the screen decide how foreshortened a card is, the specification fixes 184 x 188)
	var sc_t := w * u / maxf(flat_card_px(g0, 1.0).x, 0.001)
	var fy := h * u / maxf(flat_card_px(g0, sc_t).y, 0.001)
	var qt := Quaternion.from_euler(Vector3(-PI * 0.5, -deg_to_rad(roll), 0.0))
	var g := plane_at_h(px, 0.014 + stack * Card3D.THICK * 1.25 * sc_t)
	var p_t := g
	if lift_px > 0.0:
		var dpx := absf(cam.unproject_position(g + Vector3(0, 1, 0)).y - cam.unproject_position(g).y)
		p_t = g + Vector3(0, lift_px / maxf(dpx, 1.0), 0)
	_sh = {"g": plane_at_h(px, 0.004), "sc": sc_t, "scy": sc_t * fy, "yaw": -deg_to_rad(roll), "lift": lift, "m": m}
	var q := qt
	var pos := p_t
	var sv := Vector3(sc_t, sc_t * fy, sc_t)
	if m > 0.0:
		var p_a := cam.global_transform * px_to_anchor(px - Vector2(0, lift_px), z)
		var sa := Vector3(w * u * k / Card3D.CW, h * u * k / Card3D.CH, w * u * k / Card3D.CW)
		q = qt.slerp(qf, m)
		pos = p_t.lerp(p_a, m)
		sv = sv.lerp(sa, m)
	if back > 0.0:
		q = q * Quaternion(Vector3(0, 1, 0), PI * back)
	return Transform3D(Basis(q) * Basis.from_scale(sv), pos)

# --- hand geometry --------------------------------------------------------------

## [centre, roll, w, h] of a fan slot, in design units. The local seat is at the bottom.
func slot_pose(seat: int, idx: int, n: int) -> Array:
	var W := design_w()
	var C := W * 0.5
	var a := idx - (n - 1) * 0.5
	match rel_seat(seat):
		0:
			return [Vector2(C + a * minf(140.0, (W - 550.0) / 7.0), 1018.0 + 4.0 * a * a), 3.4 * a, 219.0, 320.0]
		2:
			return [Vector2(C + 26.0 * a, 267.0 + 1.6 * a * a), -5.0 * a, 96.0, 140.0]
		3:
			return [Vector2(306.0 - 1.6 * a * a, 466.0 + 24.0 * a), -90.0 + 5.0 * a, 96.0, 140.0]
		_:
			return [Vector2(W - 306.0 + 1.6 * a * a, 466.0 + 24.0 * a), 90.0 - 5.0 * a, 96.0, 140.0]

func slot_transform(seat: int, idx: int, n: int, lifted := false) -> Transform3D:
	var p := slot_pose(seat, idx, n)
	var c: Vector2 = p[0]
	var zoff := idx * 0.004
	if lifted and rel_seat(seat) == 0:
		c.y -= 0.26 * 320.0
		zoff += 0.2
	return pose_xf(c, p[1], p[2], p[3], 1.0, 0.0 if rel_seat(seat) == 0 else 1.0, zoff)

## Finishes every running card tween at once (never kills one: whoever awaits its `finished` would wait for ever).
func _finish_tweens() -> void:
	for c in all_cards:
		if _tweens.has(c):
			var tw: Tween = _tweens[c]
			if tw and tw.is_valid():
				tw.custom_step(1000.0)
			_tweens.erase(c)

func trick_pose(seat: int) -> Array:
	var r := rel_seat(seat)
	return [Vector2(design_w() * 0.5 + SPOT_DX[r], SPOT_Y[r]), SPOT_ROLL[r], 184.0, 188.0]

## Overlap order inside the cross: South above North where their margins meet.
func trick_stack(seat: int, k: int) -> int:
	var r := rel_seat(seat)
	return 4 if r == 0 else (0 if r == 2 else 1 + k % 2)

func trick_xf(seat: int, k := 0) -> Transform3D:
	var p := trick_pose(seat)
	return pose_xf(p[0], p[1], p[2], p[3], 0.0, 0.0, 0.0, 0.0, trick_stack(seat, k))

## Moves the cards of the current trick (and the stock) to the (new) spots, after a resize or a theme switch.
func layout_trick(_animate := true) -> void:
	if not _blk.is_empty():
		return      # a block recomputes every pose from its clock on the next frame
	_layout_stock()
	for seat in played_by:
		var id: String = played_by[seat]
		if cards.has(id) and table_cards.has(cards[id]):
			cards[id].global_transform = trick_xf(seat, table_cards.find(cards[id]))

func stock_pose(i: int, remaining: int) -> Array:
	return [Vector2(design_w() * 0.5, STOCK_POSE[1] + 0.5 * maxf(remaining - 1 - i, 0.0)), STOCK_POSE[2], STOCK_POSE[3], STOCK_POSE[4]]

func stock_xf(i: int, remaining := -1) -> Transform3D:
	var p := stock_pose(i, stock.size() if remaining < 0 else remaining)
	return pose_xf(p[0], p[1], p[2], p[3], 0.0, 1.0, 0.0, 0.0, i)

func _layout_stock() -> void:
	for i in stock.size():
		stock[i].global_transform = stock_xf(i)

func relayout(animate := true) -> void:
	for s in range(4):
		layout_hand(s, animate)

func layout_hand(seat: int, animate := true, dur := 0.32) -> void:
	var h: Array = hands[seat]
	for i in h.size():
		var c: Card3D = cards[h[i]]
		var lifted: bool = seat == local_seat and h[i] == selected and dragging == ""
		var target := slot_transform(seat, i, h.size(), lifted)
		c.hand_space = true
		if dragging == h[i]:
			continue
		if animate:
			move_card(c, target, dur, 0.0, 0.0, 0.0)
		else:
			_kill_tween(c)
			c.global_transform = target

func sort_key(id: String) -> int:
	var s := SUIT_ORDER.find(FaceBank.suit_of(id))
	return s * 10 + ORDER.find(FaceBank.rank_of(id))

func sort_hand(seat: int, animate := true) -> void:
	hands[seat].sort_custom(func(a, b): return sort_key(a) < sort_key(b))
	layout_hand(seat, animate, 0.45)

# --- card plumbing --------------------------------------------------------------

func t(d: float) -> float:
	return d * speed * (0.2 if skip_fx else 1.0)

func _kill_tween(c: Card3D) -> void:
	if _tweens.has(c):
		var tw: Tween = _tweens[c]
		if tw and tw.is_valid():
			tw.kill()
		_tweens.erase(c)

## Moves a card with an arc, a flip and a little flutter. Returns the tween (await tw.finished).
func move_card(c: Card3D, target: Transform3D, dur: float, arc := 0.0, delay := 0.0, flutter := 0.5, sway := 0.0) -> Tween:
	_kill_tween(c)
	if c.has_meta("sh"):
		c.remove_meta("sh")
	var start := c.global_transform
	var q0 := start.basis.get_rotation_quaternion()
	var q1 := target.basis.get_rotation_quaternion()
	var s0 := start.basis.get_scale()
	var s1 := target.basis.get_scale()
	var p0 := start.origin
	var p1 := target.origin
	var tw := create_tween()
	_tweens[c] = tw
	if delay > 0.0:
		tw.tween_interval(delay)
	var d := maxf(dur, 0.001)
	var dist := p0.distance_to(p1)
	var perp := Vector3(p1.z - p0.z, 0, -(p1.x - p0.x)).normalized()
	tw.tween_method(func(u: float):
		var e := u * u * (3.0 - 2.0 * u)
		var pos := p0.lerp(p1, e)
		pos.y += sin(PI * u) * arc
		if sway != 0.0:
			pos += perp * sin(u * PI * 2.0) * sway * (1.0 - u)
		var q := q0.slerp(q1, e)
		var sc := s0.lerp(s1, e)
		c.global_transform = Transform3D(Basis(q) * Basis.from_scale(sc), pos)
		var fl := sin(PI * u)
		c.set_bend(fl * 0.10 * flutter * clampf(dist * 0.35, 0.3, 1.2), fl * 0.03 * flutter, fl * 0.05 * flutter)
	, 0.0, 1.0, d)
	tw.tween_callback(func():
		c.set_bend(0.0)
		_tweens.erase(c))
	return tw

func take_from_stock() -> Card3D:
	return stock.pop_back()

## The auction's decision bar stands in front of the stock: the stock is not drawn while the bar is up, so no loose back peeks out.
func hide_stock(on: bool) -> void:
	_stock_hidden = on
	for c in stock:
		c.visible = not on

func assign(c: Card3D, id: String) -> void:
	c.set_id(id, theme)
	cards[id] = c

## Online play: another person's cards are face down and unknown to this phone, so they sit in the fan under placeholder ids
## ("hid_3"). When the card is played, shown or married, the placeholder takes the real id here. No-op if the seat already has it.
func claim(seat: int, id: String) -> void:
	var h: Array = hands[seat]
	if h.has(id):
		return
	var at := -1
	for i in h.size():
		if String(h[i]).begins_with("hid_"):
			at = i
			break
	if at < 0:
		return
	var old: String = h[at]
	var c: Card3D = cards[old]
	cards.erase(old)
	h[at] = id
	assign(c, id)

## A card that was shown on the table but was not accepted (a move that arrived too late): back into the fan.
func undo_play(seat: int, id: String) -> void:
	if not cards.has(id):
		return
	var c: Card3D = cards[id]
	table_cards.erase(c)
	played_by.erase(seat)
	hands[seat].append(id)
	if seat == local_seat:
		hands[seat].sort_custom(func(a, b): return sort_key(a) < sort_key(b))
	c.hand_space = true
	layout_hand(seat, true, 0.3)

func unassign_all() -> void:
	for c in all_cards:
		c.set_id("", theme)
	cards.clear()

## A fresh, squared stock of 32 cards at the stock spot.
func new_stock() -> void:
	hands = [[], [], [], []]
	table_cards.clear()
	played_by.clear()
	sealed_card = null
	selected = ""
	stock.clear()
	ring.visible = false
	unassign_all()
	marker.visible = false
	for i in range(32):
		var c := all_cards[i]
		c.visible = true
		c.hand_space = false
		c.seat_owner = -1
		c.set_bend(0.0)
		c.set_dim(0.0)
		c.set_glow(0.0)
		c.set_alpha(1.0)
		_kill_tween(c)
		stock.append(c)
	_layout_stock()

## The old hand dissolves in 100 ms (only anything still showing: a redeal).
func dissolve_old() -> void:
	var live: Array[Card3D] = []
	for c in all_cards:
		if c.visible:
			live.append(c)
	if live.is_empty():
		return
	var d := 0.1 * (0.0 if reduced else 1.0) + 0.001
	var tw := create_tween()
	tw.tween_method(func(k: float):
		for c in live:
			c.set_alpha(1.0 - k), 0.0, 1.0, d)
	await tw.finished
	for c in live:
		c.visible = false
		c.set_alpha(1.0)

func hide_all_cards() -> void:
	for c in all_cards:
		c.visible = false
		c.set_alpha(1.0)

func _process(dt: float) -> void:
	for w in _waits:
		w["left"] -= dt
	_tick_block(dt)
	for c in all_cards:
		var sh: MeshInstance3D = shadows[c]
		if not c.visible or c.alpha < 0.05:
			sh.visible = false
			continue
		if c.has_meta("sh"):
			var info: Dictionary = c.get_meta("sh")
			var mm: float = info["m"]
			if mm > 0.85 or c.hand_space and mm > 0.5:
				sh.visible = false
				continue
			_set_shadow(sh, info["g"], info["sc"], info["scy"], info["yaw"], info["lift"], (1.0 - mm) * c.alpha)
			continue
		var gt := c.global_transform
		var h := gt.origin.y
		var in_air := h > 0.06
		var in_stock := stock.has(c)
		if in_stock and c != stock[0]:
			sh.visible = false
			continue
		if h > 4.0 or c.hand_space:
			sh.visible = false
			continue
		var yaw := atan2(gt.basis.y.x, -gt.basis.y.z) if absf(gt.basis.y.y) < 0.9 else atan2(-gt.basis.x.z, gt.basis.x.x)
		var scv := gt.basis.get_scale()
		var sc := scv.x
		var ground := Vector3(gt.origin.x, 0.004, gt.origin.z)
		var dpx := absf(cam.unproject_position(ground + Vector3(0, 1, 0)).y - cam.unproject_position(ground).y)
		var lift_d := minf(h * dpx / unit(), 60.0) if in_air else 0.0
		var flat := absf(gt.basis.z.normalized().y)
		_set_shadow(sh, ground, sc, scv.y, yaw, lift_d, c.alpha * clampf(flat * 1.5, 0.0, 1.0))

## Debug: projected size of a card in design units (mean of opposite edges of its screen quad).
func measure(c: Card3D) -> Vector2:
	var p := c.screen_poly(cam)
	var u := unit()
	return Vector2((p[0].distance_to(p[1]) + p[3].distance_to(p[2])) * 0.5, (p[0].distance_to(p[3]) + p[1].distance_to(p[2])) * 0.5) / u

# --- blocks ---------------------------------------------------------------------------

## Runs `frame.call(ms)` every frame with the block clock (ms at normal speed). `rate` is the time scale (1 = as specified,
## less = faster play). The block ends at `dur`; skip_block() jumps there.
func run_block(dur: float, frame: Callable, rate := 1.0) -> void:
	_blk = {"t": 0.0, "dur": dur, "frame": frame, "k": 1.0 / maxf(rate, 0.05), "busy": false}
	block_skipped = false
	frame.call(0.0)
	await block_finished

func block_active() -> bool:
	return not _blk.is_empty()

func block_rate() -> float:
	var s := speed / (0.32 if reduced else 1.0)
	return minf(s, 1.0)

func skip_block() -> void:
	if _blk.is_empty():
		return
	block_skipped = true
	_blk["t"] = _blk["dur"]
	_blk["busy"] = false
	_step_block(0.0)

func skip_all() -> void:
	skip_gen += 1
	skip_block()
	_finish_tweens()

func _tick_block(dt: float) -> void:
	if _blk.is_empty() or _blk["busy"]:
		return
	_step_block(dt)

func _step_block(dt: float) -> void:
	if debug_step_ms > 0.0 and not block_skipped:
		_blk["t"] += debug_step_ms
	else:
		_blk["t"] += dt * 1000.0 * _blk["k"]
	var tt: float = minf(_blk["t"], _blk["dur"])
	var done: bool = _blk["t"] >= _blk["dur"]
	(_blk["frame"] as Callable).call(tt)
	if debug_step_ms > 0.0 and shot_cb.is_valid() and not block_skipped:
		_blk["busy"] = true
		await shot_cb.call(tt)
		if _blk.is_empty():
			return
		_blk["busy"] = false
	if done and not _blk.is_empty():
		_blk = {}
		block_finished.emit()

func wait(d: float) -> void:
	var w := {"left": t(d)}
	var gen := skip_gen
	_waits.append(w)
	while w["left"] > 0.0 and gen == skip_gen:
		await get_tree().process_frame
	_waits.erase(w)

# --- the hand: picking, lifting, playing ------------------------------------------

func hand_ids() -> Array:
	return hands[local_seat]

func card_at(p: Vector2) -> String:
	var h: Array = hands[local_seat]
	for i in range(h.size() - 1, -1, -1):
		var c: Card3D = cards[h[i]]
		if not c.visible:
			continue
		var poly := c.screen_poly(cam)
		if Geometry2D.is_point_in_polygon(p, poly):
			return h[i]
	return ""

func set_playable(ids: Array, active: bool) -> void:
	can_play = active
	playable.clear()
	for id in ids:
		playable[id] = true
	for id in hands[local_seat]:
		var c: Card3D = cards[id]
		c.set_dim(0.0 if (not active or playable.has(id)) else 1.0)
	if active and queued_id != "":
		var q := queued_id
		queued_id = ""
		if playable.has(q) and cards.has(q) and hands[local_seat].has(q):
			play_requested.emit(q)
		else:
			select("")

func select(id: String) -> void:
	var old := selected
	selected = id
	if old != "" and cards.has(old):
		cards[old].set_glow(0.0)
	if id != "":
		cards[id].set_glow(1.0 if (not can_play or playable.has(id)) else 0.0)
	layout_hand(local_seat, true, 0.16)
	card_selected.emit(id)

func wobble(id: String) -> void:
	if not cards.has(id):
		return
	var c: Card3D = cards[id]
	var tw := create_tween()
	var base := c.global_transform
	tw.tween_method(func(u: float):
		var o := cam.global_transform.basis.x * sin(u * PI * 6.0) * 0.03 * (1.0 - u)
		c.global_transform = Transform3D(base.basis, base.origin + o), 0.0, 1.0, 0.3)
	tw.tween_callback(func(): layout_hand(local_seat, false))

func _unhandled_input(event: InputEvent) -> void:
	if hand_lock:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		var p: Vector2 = event.position
		if event.pressed:
			var id := card_at(p)
			if OS.get_cmdline_user_args().has('--log'):
				print('CLICK ', p, ' -> ', id, ' vs ', view_size())
			if id != "":
				dragging = ""
				drag_start = p
				hover = id
				_press_id = id
				get_viewport().set_input_as_handled()
			else:
				_press_id = ""
				background_tapped.emit()
				get_viewport().set_input_as_handled()
		else:
			if _press_id != "":
				_release(p)
				get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		var p2: Vector2 = event.position
		if _press_id != "" and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			if dragging == "" and p2.distance_to(drag_start) > 16.0 and p2.y < drag_start.y:
				if can_play and playable.has(_press_id):
					dragging = _press_id
					select(_press_id)
					dragging = _press_id
			if dragging != "":
				_drag_to(p2)
		else:
			var id2 := card_at(p2)
			if id2 != hover:
				hover = id2
	elif event is InputEventKey and event.pressed:
		_key(event)

var _press_id := ""

func _drag_to(p: Vector2) -> void:
	var c: Card3D = cards[dragging]
	var t0 := slot_transform(local_seat, hands[local_seat].find(dragging), hands[local_seat].size(), true)
	var local_pos := px_to_anchor(p, 0.3)
	c.global_transform = Transform3D(t0.basis, cam.global_transform * local_pos)

func _release(p: Vector2) -> void:
	var id := _press_id
	_press_id = ""
	if dragging != "":
		var vs := view_size()
		var was := dragging
		dragging = ""
		if p.y < vs.y * 0.66:
			play_requested.emit(was)
		else:
			layout_hand(local_seat, true, 0.2)
		return
	# a tap
	if selected == id:
		_try_play(id)
	else:
		if can_play and not playable.has(id):
			var why := "That card cannot be played now."
			if reason_cb.is_valid():
				why = reason_cb.call(id)
			wobble(id)
			illegal_tapped.emit(id, why)
		else:
			select(id)

func _try_play(id: String) -> void:
	if not can_play:
		queued_id = id      # played as soon as it is our turn and the card is legal
		return
	if not playable.has(id):
		var why := "That card cannot be played now."
		if reason_cb.is_valid():
			why = reason_cb.call(id)
		wobble(id)
		illegal_tapped.emit(id, why)
		return
	play_requested.emit(id)

func _key(event: InputEventKey) -> void:
	var h: Array = hands[local_seat]
	if h.is_empty() or lock_select:
		return
	var i := h.find(selected)
	match event.keycode:
		KEY_LEFT:
			select(h[maxi(i - 1, 0)] if i >= 0 else h[h.size() - 1])
		KEY_RIGHT:
			select(h[mini(i + 1, h.size() - 1)] if i >= 0 else h[0])
		KEY_UP, KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			if selected != "":
				_try_play(selected)
		KEY_ESCAPE, KEY_DOWN:
			select("")

# === animations ==================================================================
# Every anim_* function is awaitable. Style names come from the theme data, never from theme ids.

func screen_of(p: Vector3) -> Vector2:
	return cam.unproject_position(p)

func _ease(x: float) -> float:
	var k := clampf(x, 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)

func _out3(x: float) -> float:
	return 1.0 - pow(1.0 - clampf(x, 0.0, 1.0), 3.0)

func _between(a: Array, b: Array, k: float) -> Array:
	return [(a[0] as Vector2).lerp(b[0], k), lerpf(a[1], b[1], k), lerpf(a[2], b[2], k), lerpf(a[3], b[3], k)]

## Where the sealed trump goes: the badge in the contract strip, face down and small.
func badge_pose() -> Array:
	return [px2d(badge_px), 0.0, badge_size * 0.69, badge_size]

func badge_back_xf() -> Transform3D:
	var p := badge_pose()
	return pose_xf(p[0], 0.0, p[2], p[3], 1.0, 1.0, 0.4)

# ---- the deal --------------------------------------------------------------------

## One round of the deal: four packets, one continuous movement round the table, as one block of 1200 ms.
## `batch` = the four contiguous deal events. `seal_id` = the local bidder's seventh card, which flies to the badge instead.
func anim_deal_round(batch: Array, seal_id := "") -> void:
	var bow: float = float(theme.data.get("deal_bow", 20))
	var lift: float = float(theme.data.get("deal_lift", 20))
	var olds := {}
	var entries: Array = []
	var remaining := stock.size()
	var n_total := remaining
	for ev in batch:
		olds[int(ev["seat"])] = hands[int(ev["seat"])].duplicate()
	for j in batch.size():
		var ev: Dictionary = batch[j]
		var s: int = ev["seat"]
		for lane in (ev["cards"] as Array).size():
			var id: String = ev["cards"][lane]
			var si := stock.size() - 1
			var c := take_from_stock()
			assign(c, id)
			c.seat_owner = s
			c.set_dim(0.0)
			c.set_glow(0.0)
			c.set_alpha(1.0)
			c.visible = true
			var sealed: bool = id == seal_id and s == local_seat
			entries.append({"c": c, "seat": s, "pk": j, "lane": lane, "id": id, "si": si, "sealed": sealed})
			if not sealed:
				hands[s].append(id)
	for s in olds:
		if s == local_seat:
			hands[s].sort_custom(func(a, b): return sort_key(a) < sort_key(b))
	var old_cards: Array = []
	for s in olds:
		for k in (olds[s] as Array).size():
			var id: String = olds[s][k]
			old_cards.append({"c": cards[id], "seat": s, "pk": _packet_of(batch, s), "from": k, "to": hands[s].find(id),
				"n_old": (olds[s] as Array).size(), "n_new": hands[s].size()})
	for e in entries:
		e["to"] = -1 if e["sealed"] else hands[e["seat"]].find(e["id"])
		e["n"] = hands[e["seat"]].size()
	var leftover: Array[Card3D] = stock.duplicate()
	var W := design_w()
	var C := W * 0.5
	var fired := {}
	var still := reduced
	var frame := func(ms: float) -> void:
		var started := 0
		for j in batch.size():
			if ms >= PACKET_STEP * j:
				started += 1
				if not fired.has("pk%d" % j):
					fired["pk%d" % j] = true
					if not block_skipped and ms < DEAL_MS - 1.0:
						sfx.emit("deal")
		if ms >= 1197.0 and not fired.has("rest"):
			fired["rest"] = true
			if not block_skipped:
				sfx_vol.emit("play", -8.0)
		var rem := n_total - 4 * started
		for i in leftover.size():
			var sp := stock_pose(i, rem)
			leftover[i].global_transform = pose_xf(sp[0], sp[1], sp[2], sp[3], 0.0, 1.0, 0.0, 0.0, i)
		for e in old_cards:
			var c: Card3D = e["c"]
			var tl: float = ms - PACKET_STEP * e["pk"]
			var a := slot_pose(e["seat"], e["from"], e["n_old"])
			var b := slot_pose(e["seat"], e["to"], e["n_new"])
			var k: float = (1.0 if tl >= 280.0 else 0.0) if still else _ease((tl - 135.0) / 248.0)
			var p := _between(a, b, k)
			var rs := rel_seat(e["seat"])
			c.hand_space = true
			place(c, p[0], p[1], p[2], p[3], 1.0, 0.0 if rs == 0 else 1.0, e["to"] * 0.004)
		for e in entries:
			var c: Card3D = e["c"]
			var tl: float = ms - PACKET_STEP * e["pk"]
			var u := clampf((tl - 14.0 * e["lane"]) / 450.0, 0.0, 1.0)
			var rs := rel_seat(e["seat"])
			var is_south: bool = rs == 0 and not e["sealed"]
			var to: Array
			if e["sealed"]:
				to = badge_pose()
			else:
				to = slot_pose(e["seat"], e["to"], e["n"])
			if u <= 0.0:
				var sp := stock_pose(e["si"], rem)
				c.visible = true
				c.set_alpha(1.0)
				c.hand_space = true
				place(c, sp[0], sp[1], sp[2], sp[3], 0.0, 1.0, 0.0, 0.0, e["si"])
				continue
			if still:
				var al := _ease((tl - 300.0) / 100.0)
				c.visible = al > 0.0
				c.hand_space = true
				c.set_alpha(al)
				place(c, to[0], to[1], to[2], to[3], 1.0, 0.0 if is_south else 1.0, e["to"] * 0.004 if e["to"] >= 0 else 0.4)
				continue
			c.visible = true
			c.set_alpha(1.0)
			var start := [Vector2(C, STOCK_POSE[1]), STOCK_POSE[2], STOCK_POSE[3], STOCK_POSE[4]]
			var travel := _out3(u * 0.81) / _out3(0.81)
			var spread := _ease((u - 0.29) / 0.71)
			var tight: Array = slot_pose(e["seat"], 0, 1) if not e["sealed"] else to.duplicate()
			tight = [tight[0], tight[1], tight[2], tight[3]]
			tight[0] = (tight[0] as Vector2) + Vector2(5.0 * (e["lane"] - 1.5), 0.0)
			tight[1] = float(tight[1]) + 2.0 * (e["lane"] - 1.5)
			var dest := _between(tight, to, spread)
			var p := _between(start, dest, travel)
			var arc := sin(PI * u)
			var height := lift * arc
			var dx: float = (to[0] as Vector2).x - C
			var dy: float = (to[0] as Vector2).y - STOCK_POSE[1]
			var ln := maxf(sqrt(dx * dx + dy * dy), 1.0)
			var pc: Vector2 = p[0]
			pc.x -= dy / ln * bow * arc
			pc.y += dx / ln * bow * arc
			var roll: float = float(p[1]) + arc * 5.0
			var back := 1.0
			if is_south:
				back = 1.0 - _ease((u - 0.30) / 0.45)
			c.hand_space = spread > 0.6
			place(c, pc, roll, p[2], p[3], spread, back, (e["to"] * 0.004 if e["to"] >= 0 else 0.4), height, e["si"])
	await run_block(DEAL_MS, frame, block_rate())
	# land exactly: the final poses are the fan slots
	for e in entries:
		e["c"].set_alpha(1.0)
		e["c"].visible = true
	for e in old_cards:
		(e["c"] as Card3D).set_alpha(1.0)
	for s in olds:
		layout_hand(s, false)
	for c3 in all_cards:
		if c3.has_meta("sh"):
			c3.remove_meta("sh")
	for e in entries:
		if e["sealed"]:
			var c: Card3D = e["c"]
			sealed_card = c
			c.hand_space = true
			c.visible = false
			c.global_transform = badge_back_xf()
	_layout_stock()

func _packet_of(batch: Array, seat: int) -> int:
	for j in batch.size():
		if int(batch[j]["seat"]) == seat:
			return j
	return 0

## The indicator: a face-down card is set aside and goes into the badge of the contract strip.
func anim_seal(seat: int) -> void:
	sfx.emit("seal")
	var c := marker
	c.set_id("", theme)
	c.visible = true
	c.set_alpha(1.0)
	c.hand_space = true
	var n: int = maxi(hands[seat].size(), 1)
	c.global_transform = slot_transform(seat, n / 2, n)
	sealed_card = c
	var tw := move_card(c, badge_back_xf(), t(0.6), 0.9, 0.0, 0.8)
	await tw.finished
	c.visible = false

## The big flat-to-camera pose used to show the indicator: upper middle of the screen, facing the player.
func hero_xf(k := 1.0) -> Transform3D:
	var vs := view_size()
	var h := vs.y * 0.34 * k
	var sc := h * px_scale() / Card3D.CH
	return anchor_xf(Transform3D(Basis.from_scale(Vector3(sc, sc, sc)), px_to_anchor(Vector2(vs.x * 0.5, vs.y * 0.43), 0.4)))

func badge_xf() -> Transform3D:
	var sc := badge_size * unit() * 0.95 * px_scale() / Card3D.CH
	return anchor_xf(Transform3D(Basis.from_scale(Vector3(sc, sc, sc)), px_to_anchor(badge_px, 0.4)))

## The bidder peeks at their own trump: the sealed card comes out of the badge and turns over for a moment.
func anim_peek(face_id: String) -> void:
	if sealed_card == null:
		return
	var c := sealed_card
	var prev := c.id
	if c == marker:
		c.set_id(face_id, theme)
	c.visible = true
	c.global_transform = badge_back_xf()
	var tw := move_card(c, hero_xf(0.62), t(0.4), 0.2, 0.0, 0.3)
	await tw.finished
	await wait(1.1)
	tw = move_card(c, badge_back_xf(), t(0.35), 0.1, 0.0, 0.3)
	await tw.finished
	c.visible = false
	if c == marker:
		c.set_id(prev, theme)

## Single hand, "clear one place" (design/direction_1_4.md): the declarer's partner R leaves the table. One block of 920 ms:
## 0-240 a withheld seventh card goes back to the original bidder (the ordinary marker is retired unseen); 240-440 the eight cards of R
## close into one packet (South's faces turn to backs in the first 140); 440-760 the packet slides out behind R's own plate and fades
## in the last 100. `hook(ms)` runs every frame (the HUD's announcement). R's cards stay in the game state, not on the table.
const CLEAR_MS := 920.0

func anim_single_clear(sitting: int, bidder_seat: int, hook: Callable) -> void:
	var W := design_w()
	var C := W * 0.5
	var rr := rel_seat(sitting)
	var keep_back := ""
	var returned: Card3D = null
	if sealed_card != null:
		var sc := sealed_card
		sealed_card = null
		if sc == marker or sc.id == "":
			sc.visible = false                           # an ordinary marker leaves unseen
		else:
			# a real withheld seventh card goes back to the bidder's fan; it turns over privately unless that hand is the one leaving
			sc.visible = true
			sc.set_alpha(1.0)
			sc.hand_space = true
			sc.global_transform = badge_back_xf()
			hands[bidder_seat].append(sc.id)
			if bidder_seat == local_seat:
				hands[bidder_seat].sort_custom(func(x, y): return sort_key(x) < sort_key(y))
			returned = sc
			if bidder_seat == sitting:
				keep_back = sc.id
			else:
				layout_hand(bidder_seat, true, t(0.24))
	var ids: Array = hands[sitting].duplicate()
	var n := ids.size()
	var cards: Array[Card3D] = []
	for id: String in ids:
		cards.append(cards_by_id(id))
	# by relative seat: [gather centre, width, height, roll, exit centre] (design units)
	var spec := {0: [Vector2(C, 960), 156.0, 228.0, 0.0, Vector2(C, 1210)],
		2: [Vector2(C, 268), 96.0, 140.0, 0.0, Vector2(C, -90)],
		3: [Vector2(296, 466), 96.0, 140.0, -90.0, Vector2(-90, 466)],
		1: [Vector2(W - 296, 466), 96.0, 140.0, 90.0, Vector2(W + 90, 466)]}
	var sp: Array = spec[rr]
	var still := reduced
	var fired := {}
	var frame := func(ms: float) -> void:
		if ms >= 240.0 and not fired.has("sweep"):
			fired["sweep"] = true
			if not block_skipped and not still:
				sfx_vol.emit("sweep", -6.0)
		var ret := _ease(ms / 240.0)
		var close := 0.0 if still else _ease((ms - 240.0) / 200.0)
		var slide := 0.0 if still else _ease((ms - 440.0) / 320.0)
		var turn := _ease((ms - 240.0) / 140.0)
		var alpha := 1.0
		if still:
			alpha = 1.0 - _ease((ms - 240.0) / 100.0)
		else:
			alpha = 1.0 - _ease((ms - 660.0) / 100.0)
		for j in n:
			var c: Card3D = cards[j]
			if c == null:
				continue
			var from := slot_pose(sitting, j, n)
			var off := Vector2(-0.6 * j, 0.6 * j)
			var gather: Array = [(sp[0] as Vector2) + off, sp[3], sp[1], sp[2]]
			var out: Array = [(sp[4] as Vector2) + off, sp[3], sp[1], sp[2]]
			if c == returned and ms < 240.0:
				# the seventh card comes back from the badge to its slot, face down (it is part of the leaving hand)
				var b := badge_pose()
				from = _between(b, from, ret)
			var p := _between(_between(from, gather, close), out, slide)
			var back := 0.0 if rr == 0 else 1.0
			if rr == 0:
				back = 1.0 if c.id == keep_back else turn
			c.visible = true
			c.hand_space = true
			c.set_alpha(alpha)
			place(c, p[0], p[1], p[2], p[3], 1.0, back, j * 0.004)
		if hook.is_valid():
			hook.call(ms)
	await run_block(CLEAR_MS, frame, block_rate())
	for c in cards:
		if c != null:
			c.visible = false
			c.set_alpha(1.0)
			c.hand_space = false
			if c.has_meta("sh"):
				c.remove_meta("sh")
	hands[sitting] = []
	relayout(false)

func cards_by_id(id: String) -> Card3D:
	return cards[id] if cards.has(id) else null

func anim_play(seat: int, id: String, quick := false) -> void:
	sfx.emit("play")
	var c: Card3D = cards[id]
	hands[seat].erase(id)
	if selected == id:
		selected = ""
	c.hand_space = false
	c.set_dim(0.0)
	c.set_glow(0.0)
	var k := table_cards.size()
	var tgt := trick_xf(seat, k)
	var dur := 0.31 if rel_seat(seat) == 0 else 0.375
	if quick:
		dur = 0.2
	table_cards.append(c)
	played_by[seat] = id
	var tw := move_card(c, tgt, t(dur), 0.7, 0.0, 0.8)
	layout_hand(seat, true, 0.3)
	await tw.finished

# ---- the trick award --------------------------------------------------------------

## Winner collects the packet and pockets it. One block of 1160 ms after the last contact. `hook(ms)` runs every frame
## (the controller drives the HUD: result label, rings, credit at 820). Returns when the packet is gone.
func anim_trick_award(winner: int, hook: Callable) -> void:
	var order: Array = []
	var win_card: Card3D = null
	for c in table_cards:
		var seat := -1
		for sdx in played_by:
			if cards.has(played_by[sdx]) and cards[played_by[sdx]] == c:
				seat = sdx
		if seat == winner:
			win_card = c
		else:
			order.append({"c": c, "seat": seat})
	if win_card != null:
		order.append({"c": win_card, "seat": winner})
	var W := design_w()
	var rw := rel_seat(winner)
	var dests := [[Vector2(W * 0.5, 912), 0.0, 91.0, 129.0], [Vector2(W - 216.0, 614), 90.0, 82.0, 117.0],
		[Vector2(W * 0.5, 281), 0.0, 81.0, 114.0], [Vector2(216.0, 614), -90.0, 82.0, 117.0]]
	var dest: Array = dests[rw]
	var still := reduced
	var fired := {}
	var n := order.size()
	var ink: Color = theme.col("panel").darkened(0.2)
	ink.a = 1.0
	ring_mat.set_shader_parameter("ink", ink)
	ring_mat.set_shader_parameter("side", theme.side_color(rel_seat(winner) % 2))
	var frame := func(ms: float) -> void:
		if ms >= 390.0 and not fired.has("sweep"):
			fired["sweep"] = true
			if not block_skipped and not still:
				sfx.emit("sweep")
		var gather := 0.0 if still else _ease((ms - 390.0) / 200.0)
		var tuck := 0.0 if still else _ease((ms - 590.0) / 460.0)
		var flip := 0.0 if still else _ease((ms - 590.0) / 200.0)
		var fade := 1.0 - (_ease((ms - 900.0) / 100.0) if still else _ease((ms - 925.0) / 125.0))
		for j in n:
			var c: Card3D = order[j]["c"]
			var seat: int = order[j]["seat"]
			var base := trick_pose(seat)
			var jj := j + (4 - n)
			var wb := trick_pose(winner)
			var pack := [(wb[0] as Vector2) + Vector2((jj - 3) * 3.0, (3 - jj) * 3.0), float(wb[1]) * 0.45, wb[2], wb[3]]
			if still or ms < 390.0:
				pack = base
			var p := _between(_between(base, pack, gather), dest, tuck)
			var pc: Vector2 = p[0]
			pc.y -= 18.0 * sin(PI * tuck)
			c.visible = true
			c.hand_space = tuck > 0.5
			c.set_alpha(fade)
			place(c, pc, p[1], p[2], p[3], tuck, flip, -0.08 - (n - j) * 0.002, 0.0, trick_stack(seat, j))
			if c == win_card:
				var show_ring := ms < (900.0 if still else 580.0)
				ring.visible = show_ring
				if show_ring:
					var cs := c.global_transform.basis.get_scale()
					var sz := Vector2(flat_card_px(c.global_position, cs.x).x, flat_card_px(c.global_position, cs.y).y)
					var extra := 25.0 * unit()
					ring.global_transform = c.global_transform * Transform3D(Basis.from_scale(Vector3((sz.x + extra) / maxf(sz.x, 1.0), (sz.y + extra) / maxf(sz.y, 1.0), 1.0)), Vector3(0, 0, -0.005))
		if hook.is_valid():
			hook.call(ms)
	await run_block(AWARD_MS, frame, block_rate())
	for item in order:
		var c2: Card3D = item["c"]
		c2.visible = false
		c2.set_alpha(1.0)
		c2.hand_space = false
	ring.visible = false
	for c3 in all_cards:
		if c3.has_meta("sh"):
			c3.remove_meta("sh")
	table_cards.clear()
	played_by.clear()

# ---- reveal, marriage ---------------------------------------------------------------

func anim_reveal(owner: int, id: String, suit: String, mode: String) -> void:
	sfx.emit("reveal")
	if sealed_card == null:
		return
	var c := sealed_card
	var is_real := c != marker
	var joins_hand := mode == "seventh"
	if not is_real:
		if joins_hand:
			# an opponent's withheld seventh card: its face-down twin in the fan gives way to the marker
			if cards.has(id):
				var twin: Card3D = cards[id]
				hands[owner].erase(id)
				twin.visible = false
				layout_hand(owner, true, 0.2)
			marker.set_id(id, theme)
			cards[id] = marker
		else:
			marker.set_id("marker_" + (suit if mode == "suit" else mode), theme)
	c.visible = true
	c.set_alpha(1.0)
	c.hand_space = true
	c.global_transform = badge_back_xf()
	# one picture at a time: the indicator comes out of the badge, turns over and rises to the middle, large, facing the player
	var hero := hero_xf()
	var vs := view_size()
	var early: bool = bool(theme.data.get("reveal_early", false))      # a decoration that starts with the turn of the card (it sits behind the card's reveal pose)
	if early:
		reveal_fx.emit(Vector2(vs.x * 0.5, vs.y * 0.43), suit, String(theme.data.get("reveal", "")))
	var tw := move_card(c, hero, t(0.42), 0.5, 0.0, 0.5)
	await tw.finished
	if not early:
		reveal_fx.emit(Vector2(vs.x * 0.5, vs.y * 0.43), suit, String(theme.data.get("reveal", "")))
	await wait(0.62)
	sealed_card = null
	if joins_hand:
		hands[owner].append(id)
		if owner == local_seat:
			hands[owner].sort_custom(func(x, y): return sort_key(x) < sort_key(y))
		c.hand_space = true
		var n: int = hands[owner].size()
		var tw2 := move_card(c, slot_transform(owner, hands[owner].find(id), n), t(0.45), 0.3, 0.0, 0.6)
		for i in n:
			if hands[owner][i] != id:
				move_card(cards[hands[owner][i]], slot_transform(owner, i, n), t(0.4), 0.0, 0.0, 0.0)
		await tw2.finished
	else:
		# it shrinks into the permanent trump badge
		var tw3 := move_card(c, badge_xf(), t(0.4), 0.0, 0.0, 0.2)
		await tw3.finished
		c.visible = false
		c.set_id("", theme)
		badge_landed.emit(suit, mode)

func anim_marriage(seat: int, pair: Array) -> void:
	sfx.emit("marriage")
	var tws: Array[Tween] = []
	var vs := view_size()
	for k in pair.size():
		var id: String = pair[k]
		var c: Card3D = cards[id]
		var h := vs.y * 0.30
		var sc := h * px_scale() / Card3D.CH
		var rot := deg_to_rad(-5.0 + k * 10.0)
		var b := Basis.from_euler(Vector3(0, 0, rot)).scaled(Vector3(sc, sc, sc))
		var p := Vector2(vs.x * 0.5 + (k - 0.5) * h * 0.78, vs.y * 0.40)
		c.hand_space = true
		tws.append(move_card(c, anchor_xf(Transform3D(b, px_to_anchor(p, 0.4 + k * 0.01))), t(0.5), 0.4, k * 0.1, 0.8))
	await tws[tws.size() - 1].finished
	burst_fx.emit(Vector2(vs.x * 0.5, vs.y * 0.40), "marriage")
	await wait(1.1)
	layout_hand(seat, true, 0.5)
	await wait(0.55)

# === live theme switching ============================================================
## Cards turn over in a wave (a shader squash, so cards in flight are not disturbed), come back in the new
## design, and the backdrop cross-fades. The new theme must be fully loaded (faces built) before this is called.
## A running deal or award keeps its clock: its poses are recomputed every frame.
## Ends a switch: every card wears the new theme. Also the way out when a switch was stopped half way (the shell calls it then).
func finish_switch() -> void:
	for c in all_cards:
		if c.get_meta("themed", "") != theme.id:
			c.set_meta("themed", theme.id)
			c.retheme(theme)
	switching = false

func switch_theme(nt: GameTheme) -> void:
	switching = true
	theme = nt
	var nb := Backdrop.new()
	backdrop_layer.add_child(nb)
	nb.set_anchors_preset(Control.PRESET_TOP_LEFT)
	nb.size = view_size()
	nb.setup(nt)
	nb.modulate.a = 0.0
	var ob := backdrop
	nb.quiet = ob.quiet                                  # reduced motion carries over to the new table
	nb.set_process(ob.is_processing())
	if nb.rain != null:
		nb.rain.visible = ob.is_processing()
	backdrop = nb
	var tb := create_tween()
	tb.tween_property(nb, "modulate:a", 1.0, 0.9)
	tb.tween_callback(func(): ob.queue_free())
	_apply_camera()
	if _blk.is_empty():
		_finish_tweens()
		relayout(true)
		layout_trick(true)
	var vs := view_size()
	for c in all_cards:
		if not c.visible:
			c.retheme(nt)
			continue
		var xn := clampf(screen_of(c.global_position).x / vs.x, 0.0, 1.0)
		var tw := create_tween()
		tw.tween_interval(xn * 0.55)
		tw.tween_method(func(u: float):
			c.set_param("wave", u)
			if u >= 0.5 and c.get_meta("themed", "") != nt.id:
				c.set_meta("themed", nt.id)
				c.retheme(nt), 0.0, 1.0, 0.5)
		tw.tween_callback(func(): c.set_param("wave", 0.0))
	await get_tree().create_timer(1.2).timeout
	finish_switch()
