extends Control
## Round portrait with a gold ring that glows when it is that player's turn.

var tex: Texture2D
var gt: GameTheme
var glow := false
var glow_k := 0.0
var mat: ShaderMaterial

func setup(t: GameTheme, portrait: Texture2D) -> void:
	gt = t
	tex = portrait

func set_glow(on: bool, k: float) -> void:
	if on != glow or (on and absf(k - glow_k) > 0.02):
		glow = on
		glow_k = k
		queue_redraw()

func _draw() -> void:
	if tex == null:
		return
	var r := size.x * 0.5
	var c := size / 2.0
	var acc: Color = gt.col("acc")
	if glow:
		for i in range(6):
			draw_circle(c, r + 4 + i * 5.0, Color(acc, (0.16 - i * 0.025) * (0.6 + glow_k * 0.8)))
	# circular crop of the portrait: polygon with uv
	var pts := PackedVector2Array()
	var uvs := PackedVector2Array()
	for i in range(64):
		var a := TAU * i / 64.0
		pts.append(c + Vector2(cos(a), sin(a)) * (r - 5))
		uvs.append(Vector2(0.5, 0.5) + Vector2(cos(a), sin(a)) * 0.5)
	draw_colored_polygon(pts, gt.col("panel"))
	draw_polygon(pts, PackedColorArray([Color.WHITE]), uvs, tex)
	draw_arc(c, r - 3, 0, TAU, 64, acc, 6.0, true)
	if glow:
		draw_arc(c, r + 3, 0, TAU, 64, Color(1, 1, 1, 0.35 + 0.4 * glow_k), 4.0, true)

func _ready() -> void:
	pass
