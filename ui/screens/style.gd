extends RefCounted

var skin: GameTheme

func _init(theme_: GameTheme) -> void:
	skin = theme_

func panel(fill: Color, edge: Color, radius := 20, border := 2) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.border_color = edge
	box.set_corner_radius_all(radius)
	box.set_border_width_all(border)
	box.content_margin_left = 28
	box.content_margin_right = 28
	box.content_margin_top = 12
	box.content_margin_bottom = 12
	return box

func label(value: String, size_: int, heading := false) -> Label:
	var item := Label.new()
	item.text = value
	item.add_theme_font_override("font", skin.display_font if heading else skin.body_font)
	item.add_theme_font_size_override("font_size", size_)
	item.add_theme_color_override("font_color", skin.col("acc" if heading else "fg"))
	item.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return item

func button(value: String, action: Callable, primary := false) -> Button:
	var item := Button.new()
	item.text = value
	item.custom_minimum_size.y = 120
	item.add_theme_font_override("font", skin.body_font)
	item.add_theme_font_size_override("font_size", 39)
	var fg := skin.col("fg")
	var acc := skin.col("acc")
	var fill := Color(skin.col("panel"), 1.0)
	var ink := Color("#12191b")
	item.add_theme_color_override("font_color", ink if primary else fg)
	item.add_theme_color_override("font_hover_color", ink if primary else fg)
	item.add_theme_color_override("font_focus_color", ink if primary else fg)
	item.add_theme_color_override("font_pressed_color", ink if primary else fg)
	item.add_theme_color_override("font_disabled_color", Color(fg, 0.62))
	item.add_theme_stylebox_override("normal", panel(acc if primary else fill, Color(acc, 0.4)))
	item.add_theme_stylebox_override("hover", panel(acc.lightened(0.13) if primary else fill.lightened(0.12), acc))
	item.add_theme_stylebox_override("pressed", panel(acc.darkened(0.12) if primary else fill.lightened(0.19), acc))
	item.add_theme_stylebox_override("disabled", panel(fill, Color(acc, 0.2)))
	item.add_theme_stylebox_override("focus", panel(Color.TRANSPARENT, fg, 20, 5))
	if action.is_valid():
		item.pressed.connect(func():
			Audio.sfx("button")
			action.call())
	return item

func column(gap := 14) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", gap)
	return box

func row(gap := 16) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", gap)
	return box

func picture(texture: Texture2D, extent: Vector2, cover := false) -> TextureRect:
	var rect := TextureRect.new()
	rect.texture = texture
	rect.custom_minimum_size = extent
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED if cover else TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return rect

func block(content: Control) -> PanelContainer:
	var frame := PanelContainer.new()
	frame.add_theme_stylebox_override("panel", panel(Color(skin.col("panel").darkened(0.23), 0.96), Color(skin.col("acc"), 0.32)))
	frame.add_child(content)
	return frame
