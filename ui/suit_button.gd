class_name SuitButton
extends Button
## A big button showing a suit symbol, used for choosing trump.

var gt: GameTheme
var suit := "h"

func setup_suit(t: GameTheme, s: String, hud: Hud) -> void:
	gt = t
	suit = s
	text = ""
	custom_minimum_size = Vector2(130, 120)
	for st in ["normal", "hover", "pressed", "disabled", "focus"]:
		var sb := StyleBoxFlat.new()
		sb.set_corner_radius_all(22)
		sb.border_color = gt.col("acc")
		sb.set_border_width_all(2)
		sb.bg_color = gt.col("paper")
		if st == "hover":
			sb.bg_color = gt.col("paper").lightened(0.2)
		elif st == "pressed":
			sb.bg_color = gt.col("acc")
		elif st == "focus":
			sb.bg_color = Color(0, 0, 0, 0)
			sb.set_border_width_all(0)
		sb.shadow_color = Color(0, 0, 0, 0.35)
		sb.shadow_size = 5
		sb.shadow_offset = Vector2(0, 3)
		add_theme_stylebox_override(st, sb)

func _draw() -> void:
	if gt == null:
		return
	var col: Color = gt.col("red") if (suit == "h" or suit == "d") else gt.col("black")
	var poly := SvgPath.suit_polygon(suit)
	var out := PackedVector2Array()
	var k := minf(size.x, size.y) * 0.58 / 100.0
	for p in poly:
		out.append(size * 0.5 + (p - Vector2(50, 50)) * k)
	draw_colored_polygon(out, col)
