extends RefCounted
## Theme and music packs. On the desktop and on Android everything is in the main pack and ensure() returns at once.
## In the browser only the first theme is in the main pack; the others (packs/<id>.pck) and all music
## (packs/music-<id>.pck) are fetched on demand, with a progress bar and a friendly retry when the network fails.

static var _music_busy := {}

static func has_theme(id: String) -> bool:
	return FileAccess.file_exists("res://themes/%s/faces/7s.face" % id)

static func has_music(id: String) -> bool:
	return not OS.has_feature("web") or ResourceLoader.exists("res://audio/%s/music_1.ogg" % id)

static func _url(name: String) -> String:
	var base := str(JavaScriptBridge.eval("new URL('packs/', window.location.href).href"))
	return base + name + ".pck"

## Downloads packs/<name>.pck into user://packs and mounts it. Returns "" on success, else a reason.
static func _download(host: Node, name: String, progress: Callable) -> String:
	DirAccess.make_dir_recursive_absolute("user://packs")
	var path := "user://packs/%s.pck" % name
	var req := HTTPRequest.new()
	req.accept_gzip = false  # the browser has already unpacked it
	req.download_file = path
	req.timeout = 60.0
	host.add_child(req)
	var done := {"res": []}
	req.request_completed.connect(func(result: int, code: int, _h, _b): done["res"] = [result, code])
	var err := req.request(_url(name))
	if err != OK:
		req.queue_free()
		return "request failed (%d)" % err
	while done["res"].is_empty():
		var total := req.get_body_size()
		if progress.is_valid():
			progress.call(float(req.get_downloaded_bytes()) / total if total > 0 else -1.0)
		await host.get_tree().process_frame
	var res: Array = done["res"]
	req.queue_free()
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		return "network error %d, status %d" % [res[0], res[1]]
	if not ProjectSettings.load_resource_pack(path, false):
		return "the downloaded file could not be opened"
	return ""

static func ensure(host: Node, id: String, title := "") -> bool:
	if not OS.has_feature("web") or has_theme(id):
		return true
	var ui := _Dialog.new(title if title != "" else "the " + id + " table")
	host.add_child(ui)
	var ok := false
	while true:
		ui.show_progress()
		var why: String = await _download(host, id, ui.set_progress)
		if why == "":
			ok = true
			break
		push_warning("pack %s: %s" % [id, why])
		ui.show_failure()
		if not await ui.answered():
			break
	ui.queue_free()
	return ok

## Music is not needed to play: fetched quietly in the background, then the callback runs.
static func fetch_music(host: Node, id: String, then: Callable) -> void:
	if has_music(id) or _music_busy.has(id):
		return
	_music_busy[id] = true
	for attempt in range(3):
		var why: String = await _download(host, "music-" + id, Callable())
		if why == "":
			_music_busy.erase(id)
			then.call()
			return
		await host.get_tree().create_timer(4.0 * (attempt + 1)).timeout
	_music_busy.erase(id)

class _Dialog extends CanvasLayer:
	signal choice(retry: bool)
	var bar: ProgressBar
	var label: Label
	var row: HBoxContainer
	var what := ""

	func _init(what_: String) -> void:
		what = what_
		layer = 95
		process_mode = Node.PROCESS_MODE_ALWAYS
		var dim := ColorRect.new()
		dim.color = Color(0.02, 0.05, 0.06, 0.78)
		dim.set_anchors_preset(Control.PRESET_FULL_RECT)
		add_child(dim)
		var panel := PanelContainer.new()
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color("#0d2b2a")
		sb.border_color = Color("#e0ac4c")
		sb.set_border_width_all(3)
		sb.set_corner_radius_all(26)
		sb.set_content_margin_all(36)
		panel.add_theme_stylebox_override("panel", sb)
		panel.set_anchors_preset(Control.PRESET_CENTER)
		panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
		panel.grow_vertical = Control.GROW_DIRECTION_BOTH
		dim.add_child(panel)
		var v := VBoxContainer.new()
		v.add_theme_constant_override("separation", 22)
		v.custom_minimum_size.x = 900
		panel.add_child(v)
		label = Label.new()
		label.add_theme_font_size_override("font_size", 44)
		label.add_theme_color_override("font_color", Color("#fbf0d8"))
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(label)
		bar = ProgressBar.new()
		bar.custom_minimum_size.y = 28
		bar.show_percentage = false
		bar.indeterminate = true
		v.add_child(bar)
		row = HBoxContainer.new()
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_theme_constant_override("separation", 24)
		v.add_child(row)
		for pair in [["Try again", true], ["Not now", false]]:
			var b := Button.new()
			b.text = pair[0]
			b.custom_minimum_size = Vector2(300, 120)
			b.add_theme_font_size_override("font_size", 40)
			var retry: bool = pair[1]
			b.pressed.connect(func(): choice.emit(retry))
			row.add_child(b)
		row.visible = false

	func show_progress() -> void:
		label.text = "Fetching %s…" % what
		bar.visible = true
		bar.indeterminate = true
		row.visible = false

	func set_progress(f: float) -> void:
		if f < 0.0:
			bar.indeterminate = true
		else:
			bar.indeterminate = false
			bar.value = f * 100.0

	func show_failure() -> void:
		label.text = "Could not fetch %s. Please check your connection." % what
		bar.visible = false
		row.visible = true
		(row.get_child(0) as Control).grab_focus()

	func answered() -> bool:
		return await choice
