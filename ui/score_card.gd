class_name ScoreCard
extends Control
## A little "six" card used for the match score: the red six counts wins, the black six counts losses.
## Pips turn over one by one.

var gt: GameTheme
var suit := "h"
var count := 0
var shown := 0
var flip := {}          # pip index -> 0..1 progress of the turn

func setup(t: GameTheme, s: String) -> void:
	gt = t
	suit = s
	custom_minimum_size = Vector2(66, 96)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func set_count(n: int, animate := true) -> void:
	n = clampi(n, 0, 6)
	if not animate:
		count = n
		shown = n
		flip.clear()
		queue_redraw()
		return
	var from := count
	count = n
	var tw := create_tween()
	if n > from:
		for i in range(from, n):
			tw.tween_method(func(v: float): flip[i] = v; queue_redraw(), 0.0, 1.0, 0.35)
	else:
		for i in range(from - 1, n - 1, -1):
			tw.tween_method(func(v: float): flip[i] = 1.0 - v; queue_redraw(), 0.0, 1.0, 0.25)
	tw.tween_callback(func(): shown = count; flip.clear(); queue_redraw())

func _draw() -> void:
	if gt == null:
		return
	var w := size.x
	var h := size.y
	var red := suit == "h"
	var col: Color = gt.col("red") if red else gt.col("black")
	var sb := StyleBoxFlat.new()
	sb.bg_color = gt.col("paper")
	sb.set_corner_radius_all(int(w * 0.09))
	sb.border_color = gt.col("gold")
	sb.set_border_width_all(2)
	draw_style_box(sb, Rect2(Vector2.ZERO, size))
	var poly := SvgPath.suit_polygon(suit)
	var cols := [0.3, 0.7]
	var rows := [0.2, 0.5, 0.8]
	for i in range(6):
		var cx: float = cols[i % 2] * w
		var cy: float = rows[i / 2] * h
		var k := 0.0
		if flip.has(i):
			k = flip[i]
		elif i < shown:
			k = 1.0
		var sz := w * 0.3
		var out := PackedVector2Array()
		var sx := maxf(absf(cos(k * PI)), 0.0) if flip.has(i) else 1.0
		var front := k >= 0.5 or not flip.has(i) and i < shown
		if flip.has(i):
			sx = absf(cos(k * PI))
			front = k >= 0.5
		for p in poly:
			var q := (p - Vector2(50, 50)) * sz / 100.0
			if cy > h * 0.55:
				q = -q
			out.append(Vector2(cx + q.x * sx, cy + q.y))
		if sx < 0.06:
			continue
		if front:
			draw_colored_polygon(out, col)
		else:
			var closed := out.duplicate()
			closed.append(out[0])
			draw_polyline(closed, Color(col, 0.28), 1.5, true)
