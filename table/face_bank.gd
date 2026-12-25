class_name FaceBank
extends RefCounted
## Card faces at run time: baked WebP files (themes/<id>/faces/, made by tools/bake_faces.gd) are decoded,
## given mipmaps and compressed for the GPU. The vector drawing code is used by the bake tool only.
## The larger-indices setting is an overlay: a small patch per card pasted over the two corners.

const W := 1024
const H := 1496
const PATCH := Vector2i(216, 540)     # corner patch size in face pixels
const RANKS := ["7", "8", "9", "10", "J", "Q", "K", "A"]
const SUITS := ["s", "h", "d", "c"]
const MARKERS := ["marker_s", "marker_h", "marker_d", "marker_c", "marker_joker", "marker_reverse"]

static func all_cards() -> Array[String]:
	var out: Array[String] = []
	for s in SUITS:
		for r in RANKS:
			out.append(r + s)
	return out

static func all_ids() -> Array[String]:
	var out := all_cards()
	out.append_array(MARKERS)
	return out

static func rank_of(c: String) -> String:
	return c.substr(0, c.length() - 1)

static func suit_of(c: String) -> String:
	return c.substr(c.length() - 1)

static func is_high(c: String) -> bool:
	var r := rank_of(c)
	return r == "J" or r == "9"

static func _decode(path: String) -> Image:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return null
	var img := Image.new()
	if img.load_webp_from_buffer(bytes) != OK:
		return null
	return img

## The Image work of one face: decode, optional larger-indices patch, shrink (exports), mipmaps and compression.
## Pure CPU work, so it runs on a worker thread.
static func _prepare(job: Dictionary, dir: String, large: bool) -> void:
	var id: String = job["id"]
	var img := _decode(dir + "faces/%s.face" % id)
	if img == null:
		return
	if large and not id.begins_with("marker_"):
		var patch := _decode(dir + "faces/large/%s.face" % id)
		if patch != null:
			img.convert(Image.FORMAT_RGB8)
			patch.convert(Image.FORMAT_RGB8)
			var size := patch.get_size()           # PATCH for most themes; a theme with a mark under the corner pip bakes a taller one ("patch_height")
			img.blit_rect(patch, Rect2i(Vector2i.ZERO, size), Vector2i.ZERO)
			patch.rotate_180()
			img.blit_rect(patch, Rect2i(Vector2i.ZERO, size), Vector2i(W, H) - size)
	if GameTheme.low_memory():
		img.convert(Image.FORMAT_RGB8)
		img.shrink_x2()
	job["out"] = GameTheme.finish_image(img)

## Loads (or reloads) every face of a theme into t.faces. Decoding and compressing run on worker threads (web: inline, one
## card per frame); the textures are uploaded two per frame so a theme switch never stalls a frame. Call with await.
static func load_all(host: Node, t: GameTheme, large := false, progress: Callable = Callable()) -> void:
	var ids := all_ids()
	var tree := host.get_tree()
	var threaded := not OS.has_feature("web")
	var jobs: Array = []
	for id in ids:
		var job := {"id": id, "out": null, "task": -1}
		if threaded:
			job["task"] = WorkerThreadPool.add_task(_prepare.bind(job, t.dir, large))
		jobs.append(job)
	var i := 0
	for job in jobs:
		if threaded:
			while not WorkerThreadPool.is_task_completed(job["task"]):
				await tree.process_frame
			WorkerThreadPool.wait_for_task_completion(job["task"])
		else:
			_prepare(job, t.dir, large)
		if job["out"] == null:
			push_error("missing baked face %s%s" % [t.dir, job["id"]])
		else:
			t.faces[job["id"]] = ImageTexture.create_from_image(GameTheme.gpu_compress(job["out"]))
			job["out"] = null
		i += 1
		if progress.is_valid():
			progress.call(float(i) / ids.size())
		if i % 2 == 0 or not threaded:
			await tree.process_frame
