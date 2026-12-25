class_name MatchDetail
extends HBoxContainer
## The traditional match score: for each side the red six (wins) and the black six (losses) with turning pips, and the number.
## Shown with the hand result and on the pause page.

func setup(gt: GameTheme, score: Array, font: Font) -> void:
	for c in get_children():
		remove_child(c)
		c.queue_free()
	add_theme_constant_override("separation", 40)
	alignment = BoxContainer.ALIGNMENT_CENTER
	for side in range(2):
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 0)
		var name_l := Label.new()
		name_l.text = ("●  US" if side == 0 else "◆  THEM")
		name_l.add_theme_font_override("font", font)
		name_l.add_theme_font_size_override("font_size", 30)
		name_l.add_theme_color_override("font_color", gt.side_color(side))
		name_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(name_l)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		var v: int = int(score[side])
		for s in ["h", "s"]:
			var sc := ScoreCard.new()
			sc.setup(gt, s)
			sc.custom_minimum_size = Vector2(60, 88)
			row.add_child(sc)
			sc.set_count(maxi(v, 0) if s == "h" else maxi(-v, 0), false)
		col.add_child(row)
		var num := Label.new()
		num.text = ("+%d" % v) if v > 0 else str(v).replace("-", "−")
		num.add_theme_font_override("font", font)
		num.add_theme_font_size_override("font_size", 40)
		num.add_theme_color_override("font_color", gt.side_color(side))
		num.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(num)
		add_child(col)
