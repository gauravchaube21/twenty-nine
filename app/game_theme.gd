class_name GameTheme
extends RefCounted
## One loaded theme: palette, fonts, textures and camera calibration.
## Only the active theme is kept in memory. Big textures are compressed on load (S3TC, or ETC2 on phones),
## so one theme holds about 45 MB of GPU memory: the table 5.5, 38 faces about 1 MB each, back, portraits.

var id := ""
var dir := ""
var data: Dictionary = {}
var display_font: Font
var body_font: Font
var palette: Dictionary = {}
var backdrop: Texture2D
var backdrop_w := 0                 # width in pixels of the table picture now loaded
var back_tex: Texture2D
var court_tex: Dictionary = {}
var portraits: Array[Texture2D] = []
var faces: Dictionary = {}  # card id -> ImageTexture (1024x1496, mipmapped, compressed)

## Export templates have no texture compressor (the web template prints "_image_compress_bc_func is null", the Android one has
## no etcpak compressor either), only the editor binary has. So an exported game keeps textures uncompressed and smaller
## (faces and backs at half size; the table 2560 wide on small windows, full width above); only the editor binary compresses at load.
static func low_memory() -> bool:
	return not OS.has_feature("editor")

## Thread-safe half of making a texture: RGB8 with mipmaps.
static func finish_image(img: Image, mips := true) -> Image:
	if img.get_format() != Image.FORMAT_RGB8:
		img.convert(Image.FORMAT_RGB8)
	if mips and not img.has_mipmaps():
		img.generate_mipmaps()
	return img

## GPU compression (S3TC, or ETC2 on phones). Main thread only: the compressor crashed now and then when it ran on a worker
## thread while the main thread rendered frames (editor binary; exports have no compressor and skip this).
static func gpu_compress(img: Image) -> Image:
	if low_memory():
		return img
	if OS.has_feature("s3tc"):
		img.compress(Image.COMPRESS_S3TC, Image.COMPRESS_SOURCE_SRGB)
	elif OS.has_feature("etc2"):
		img.compress(Image.COMPRESS_ETC2, Image.COMPRESS_SOURCE_SRGB)
	return img

static func compress_image(img: Image, mips := true) -> Image:
	return gpu_compress(finish_image(img, mips))

static func make_texture(img: Image, mips := true) -> ImageTexture:
	return ImageTexture.create_from_image(compress_image(img, mips))

static func _begin(theme_id: String) -> GameTheme:
	var t := GameTheme.new()
	t.id = theme_id
	t.dir = "res://themes/%s/" % theme_id
	var f := FileAccess.open(t.dir + "theme.json", FileAccess.READ)
	t.data = JSON.parse_string(f.get_as_text())
	t.display_font = load(t.dir + t.data["fonts"]["display"])
	t.body_font = load(t.dir + t.data["fonts"]["body"])
	for k in t.data["palette"]:
		t.palette[k] = Color(t.data["palette"][k])
	return t

## The Image work of a texture (resize, mipmaps): pure CPU, so it can run on a worker thread. The big table, the back and the
## portraits are kept uncompressed (the table at most 2560 wide, about 15 MB); only the 38 faces are GPU compressed.
static func prepare_image(img: Image, max_w: int, mips := true) -> Image:
	var w := img.get_width()
	var h := img.get_height()
	if max_w > 0 and w > max_w:
		h = int(h * float(max_w) / w)
		w = max_w
	if w != img.get_width():
		img.resize(w, h, Image.INTERPOLATE_LANCZOS)
	return finish_image(img, mips)

## The one decision about the table picture's size: the full source width (the theme's max_width, 3840 for the 4K art) when the
## window is more than 2560 real pixels wide, else at most 2560 (phones and small windows save memory).
static func backdrop_width(max_w: int, window_px := -1) -> int:
	var px := window_px if window_px >= 0 else DisplayServer.window_get_size().x
	return max_w if px > 2560 else mini(max_w, 2560)

func wanted_backdrop_width() -> int:
	return GameTheme.backdrop_width(int(data["backdrop"].get("max_width", 3840)))

func _backdrop_max_w() -> int:
	return wanted_backdrop_width()

## Loads the table picture again at another width (the window grew or shrank). Call with await; sets `backdrop`.
func reload_backdrop(host: Node, width: int) -> void:
	var tree := host.get_tree()
	var img: Image = (load(dir + data["backdrop"]["image"]) as Texture2D).get_image()
	await tree.process_frame
	var job := {"out": null}
	if OS.has_feature("web"):
		job["out"] = GameTheme.prepare_image(img, width)
	else:
		var tid := WorkerThreadPool.add_task(func(): job["out"] = GameTheme.prepare_image(img, width))
		while not WorkerThreadPool.is_task_completed(tid):
			await tree.process_frame
		WorkerThreadPool.wait_for_task_completion(tid)
	await tree.process_frame
	backdrop = ImageTexture.create_from_image(job["out"])
	backdrop_w = width

func _back_max_w() -> int:
	var bmax: int = int(data.get("back_max_width", 1024))
	return mini(bmax, 512) if low_memory() else bmax

## Synchronous load (tools, tests). `courts` = also load the court pictures, which only the face baking tool needs.
static func load_theme(theme_id: String, courts := true) -> GameTheme:
	var t := _begin(theme_id)
	t.backdrop_w = t._backdrop_max_w()
	t.backdrop = ImageTexture.create_from_image(prepare_image((load(t.dir + t.data["backdrop"]["image"]) as Texture2D).get_image(), t.backdrop_w))
	t.back_tex = ImageTexture.create_from_image(prepare_image((load(t.dir + t.data["back"]) as Texture2D).get_image(), t._back_max_w()))
	if courts:
		for r in t.data["courts"]:
			t.court_tex[r] = load(t.dir + t.data["courts"][r])
	for p in t.data["portraits"]:
		t.portraits.append(ImageTexture.create_from_image(prepare_image((load(t.dir + p) as Texture2D).get_image(), 0)))
	return t

## Loads a theme without stalling the frame: the sources are read one per frame, the heavy Image work (resize, mipmaps,
## compression) runs on worker threads where the platform has them, and the textures are uploaded one per frame.
## Call with await. Web exports have no threads: the same steps run on the main thread, a frame apart.
static func load_async(host: Node, theme_id: String) -> GameTheme:
	var t := _begin(theme_id)
	var tree := host.get_tree()
	await tree.process_frame
	var threaded := not OS.has_feature("web") 
	var sources: Array = [[t.dir + t.data["backdrop"]["image"], t._backdrop_max_w()], [t.dir + t.data["back"], t._back_max_w()]]
	for p in t.data["portraits"]:
		sources.append([t.dir + p, 0])
	t.backdrop_w = t._backdrop_max_w()
	var jobs: Array = []
	for src in sources:
		var img: Image = (load(src[0]) as Texture2D).get_image()      # decoding the imported picture: one source per frame
		var job := {"img": img, "out": null, "task": -1}
		if threaded:
			job["task"] = WorkerThreadPool.add_task(func(): job["out"] = prepare_image(job["img"], src[1]))
		jobs.append(job)
		await tree.process_frame
	var textures: Array = []
	for k in jobs.size():
		var job: Dictionary = jobs[k]
		if threaded:
			while not WorkerThreadPool.is_task_completed(job["task"]):
				await tree.process_frame
			WorkerThreadPool.wait_for_task_completion(job["task"])
		else:
			job["out"] = prepare_image(job["img"], sources[k][1])
			await tree.process_frame
		textures.append(ImageTexture.create_from_image(job["out"]))
		await tree.process_frame
	t.backdrop = textures[0]
	t.back_tex = textures[1]
	for k in range(2, textures.size()):
		t.portraits.append(textures[k])
	return t

## The court pictures are only needed while the faces are drawn.
func release_courts() -> void:
	court_tex.clear()

func col(key: String) -> Color:
	return palette[key]

## The table's own name for a seat (what a blank override falls back to).
## `seat` here is relative to the local seat (0 = You, 1 = East, 2 = North, 3 = West), as in the names editor.
func default_name(seat: int) -> String:
	if seat == 0:
		return "You"
	return data["seat_names"][str(seat)]

## Online play (P2): the seat that sits at the bottom of this phone, and the names the other people gave (absolute seat -> name).
## Local play keeps 0 and {}. The theme is only the one place that turns an absolute seat into what is shown for it.
var local_seat := 0
var human_names: Dictionary = {}

func rel(seat: int) -> int:
	return posmod(seat - local_seat, 4)

## The name shown for an (absolute) seat: "You" for the local seat, a person's own name, else the player's choice for that
## relative seat (Settings > Player names), else the table's.
func seat_name(seat: int) -> String:
	var r := rel(seat)
	if r == 0:
		return "You"
	if human_names.has(seat):
		return String(human_names[seat])
	return PlayerNames.display(r, data["seat_names"][str(r)])

## The side colour of the active table: 0 = us (seats 0 and 2), 1 = them.
func side_color(side: int) -> Color:
	var d: Dictionary = data.get("sides", {})
	return Color(String(d.get("us" if side == 0 else "them", "#ffda88" if side == 0 else "#89e1da")))

func seat_portrait(seat: int) -> Texture2D:
	if seat == 0:
		return null
	return portraits[int(data["seat_portrait"][str(seat)])]

## Name and thumbnail for the theme chooser, without loading a whole theme.
static func peek(theme_id: String) -> Dictionary:
	var f := FileAccess.open("res://themes/%s/theme.json" % theme_id, FileAccess.READ)
	var d: Dictionary = JSON.parse_string(f.get_as_text())
	d["thumb_tex"] = load("res://themes/%s/%s" % [theme_id, d["thumb"]])
	return d

## Ids of the themes whose theme.json is present, also in an exported build (other themes' art may still be in a pack to fetch).
static func installed() -> Array[String]:
	var ids: Array[String] = []
	for entry in ResourceLoader.list_directory("res://themes"):
		if entry.ends_with("/") and FileAccess.file_exists("res://themes/" + entry + "theme.json"):
			ids.append(entry.trim_suffix("/"))
	var rank := {}
	for id in ids:
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://themes/%s/theme.json" % id))
		rank[id] = int(d.get("order", 99)) if d is Dictionary else 99
	ids.sort_custom(func(a, b): return rank[a] < rank[b] or (rank[a] == rank[b] and a < b))
	return ids
