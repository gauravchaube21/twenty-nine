extends CardFaces
## Tool only: the face with larger corner indices (rank and pip), used to bake the overlay patches.

func _init() -> void:
	mark_dy = 15.0            # the corner pip is larger: a mark under it moves down (the patch of such a theme is taller, "patch_height")

func _index(c: String, col: Color) -> void:
	var rank := rank_of(c)
	draw_string(gtheme.display_font, Vector2(-9, 53), rank,
		HORIZONTAL_ALIGNMENT_CENTER, 60, _fit(gtheme.display_font, rank, 62, 38.0), col)
	_pip(suit_of(c), Vector2(22, 79), 33, false, col)
