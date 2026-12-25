extends SceneTree
## Renders the card faces of every theme once and stores them as lossy WebP in themes/<id>/faces/
## (plus the larger-indices corner patches in faces/large/). Needs a display (software GL is fine):
##   DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1 godot --path . --rendering-method gl_compatibility --audio-driver Dummy \
##     --resolution 1280x720 -s tools/bake_faces.gd -- [theme ids...] [--quality 0.9]
## Run `godot --headless --path . --import` first when art changed.

const LargeIndices = preload("res://tools/large_indices.gd")
const SS := 2                     # supersampling

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var quality := 0.88
	var ids: Array[String] = []
	var i := 0
	while i < args.size():
		if args[i] == "--quality":
			quality = float(args[i + 1])
			i += 2
			continue
		ids.append(args[i])
		i += 1
	if ids.is_empty():
		for entry in DirAccess.get_directories_at("res://themes"):
			if FileAccess.file_exists("res://themes/%s/theme.json" % entry):
				ids.append(entry)
		ids.sort()
	for id in ids:
		var t0 := Time.get_ticks_msec()
		var t := GameTheme.load_theme(id)
		DirAccess.make_dir_recursive_absolute("res://themes/%s/faces/large" % id)
		await _bake(t, CardFaces, quality, false)
		await _bake(t, LargeIndices, quality, true)
		print("baked ", id, " in ", (Time.get_ticks_msec() - t0) / 1000, " s")
	quit()

func _bake(t: GameTheme, script: GDScript, quality: float, patches: bool) -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(FaceBank.W * SS, FaceBank.H * SS)
	vp.transparent_bg = false
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var canvas: CardFaces = script.new()
	vp.add_child(canvas)
	root.add_child(vp)
	canvas.scale = Vector2(SS, SS)
	canvas.setup(t)
	var ids: Array[String] = FaceBank.all_cards() if patches else FaceBank.all_ids()
	var bytes := 0
	for c in ids:
		canvas.show_card(c)
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var img := vp.get_texture().get_image()
		img.convert(Image.FORMAT_RGB8)
		img.resize(FaceBank.W, FaceBank.H, Image.INTERPOLATE_LANCZOS)
		var path := "res://themes/%s/faces/%s%s.face" % [t.id, "large/" if patches else "", c]
		if patches:
			img = img.get_region(Rect2i(Vector2i.ZERO, Vector2i(FaceBank.PATCH.x, int(t.data.get("patch_height", FaceBank.PATCH.y)))))
			img.save_webp(path, true, 0.95)
		else:
			img.save_webp(path, true, quality)
		bytes += FileAccess.get_size(path) if false else FileAccess.open(path, FileAccess.READ).get_length()
	print("  ", t.id, " ", "large patches" if patches else "faces", " ", ids.size(), " files, ", bytes / 1024, " KB")
	vp.queue_free()
