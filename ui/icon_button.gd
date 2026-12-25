class_name IconButton
extends Control
## A round icon button with a 120-unit touch target (about 47 dp on a phone) and a smaller drawn shape.
## Kinds: menu, theme, last, speed, peek.

signal pressed

var gt: GameTheme
var kind := "menu"
var level := 1          # speed: 0 calm, 1 normal, 2 fast
var _down := false
var _hover := false

func setup(t: GameTheme, k: String) -> void:
	gt = t
	kind = k
	custom_minimum_size = Vector2(120, 120)
	size = Vector2(120, 120)
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_entered.connect(func(): _hover = true; queue_redraw())
	mouse_exited.connect(func(): _hover = false; _down = false; queue_redraw())

func _gui_input(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			_down = true
			queue_redraw()
		else:
			if _down:
				_down = false
				queue_redraw()
				pressed.emit()
				Audio.sfx("button")
		accept_event()

func _draw() -> void:
	if gt == null:
		return
	var c := size * 0.5
	var r := 42.0
	var bg: Color = gt.col("panel")
	bg.a = 0.96
	if _down:
		bg = bg.lightened(0.3)
	elif _hover:
		bg = bg.lightened(0.14)
	draw_circle(c + Vector2(0, 4), r + 1, Color(0, 0, 0, 0.3))
	draw_circle(c, r, bg)
	draw_arc(c, r, 0, TAU, 48, gt.col("acc"), 3.0, true)
	var fg: Color = gt.col("fg")
	match kind:
		"menu":
			for i in range(3):
				draw_line(c + Vector2(-20, -16 + i * 16), c + Vector2(20, -16 + i * 16), fg, 5.0, true)
		"theme":
			var cols := [gt.col("red"), gt.col("acc"), gt.col("black"), gt.col("fg")]
			for i in range(4):
				var a := TAU * i / 4.0 + PI * 0.25
				draw_circle(c + Vector2(cos(a), sin(a)) * 14.0, 10.0, cols[i])
				draw_arc(c + Vector2(cos(a), sin(a)) * 14.0, 10.0, 0, TAU, 20, Color(fg, 0.7), 1.5, true)
		"last":
			for k in range(2):
				var xf := Transform2D(deg_to_rad(-14.0 + 28.0 * k), c + Vector2(-5.0 + 10.0 * k, 0))
				var pts := PackedVector2Array()
				for p in [Vector2(-13, -19), Vector2(13, -19), Vector2(13, 19), Vector2(-13, 19)]:
					pts.append(xf * p)
				draw_colored_polygon(pts, gt.col("paper") if k == 1 else Color(gt.col("paper"), 0.6))
				draw_polyline(pts + PackedVector2Array([pts[0]]), gt.col("acc"), 2.0, true)
			# a small turn-back arrow
			draw_arc(c + Vector2(0, 0), 31.0, deg_to_rad(200), deg_to_rad(330), 16, gt.col("acc"), 3.0, true)
		"speed":
			for i in range(level + 1):
				var x := -16.0 + i * 16.0
				draw_polyline(PackedVector2Array([c + Vector2(x - 6, -16), c + Vector2(x + 6, 0), c + Vector2(x - 6, 16)]), fg, 5.0, true)
		"peek":
			var pts2 := PackedVector2Array()
			for i in range(25):
				var u := -1.0 + 2.0 * i / 24.0
				pts2.append(c + Vector2(u * 26.0, -(1.0 - u * u) * 15.0))
			for i in range(24, -1, -1):
				var u2 := -1.0 + 2.0 * i / 24.0
				pts2.append(c + Vector2(u2 * 26.0, (1.0 - u2 * u2) * 15.0))
			draw_polyline(pts2 + PackedVector2Array([pts2[0]]), fg, 3.0, true)
			draw_circle(c, 8.0, gt.col("acc"))

func set_level(l: int) -> void:
	level = l
	queue_redraw()
