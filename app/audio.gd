extends Node
const Packs = preload("res://app/packs.gd")
## Audio hooks. sfx(name) and play_music(theme) load from audio/<theme>/ when present and stay silent otherwise.
## Registered as the autoload "Audio".

const NAMES := ["shuffle", "deal", "lift", "play", "sweep", "bid", "pass", "seal", "ask", "reveal", "marriage",
	"win_hand", "lose_hand", "win_match", "lose_match", "button"]
var theme_id := ""
var music: AudioStreamPlayer
var _cache := {}
var volume_sfx := 1.0
var volume_music := 0.6

func _ready() -> void:
	music = AudioStreamPlayer.new()
	add_child(music)

func set_theme_id(id: String) -> void:
	theme_id = id
	_cache.clear()

func _find(kind: String, n: String) -> AudioStream:
	for ext in ["ogg", "wav", "mp3"]:
		var p := "res://audio/%s/%s.%s" % [theme_id, n, ext]
		if ResourceLoader.exists(p):
			return load(p)
	return null

func sfx(n: String, db := 0.0) -> void:
	if theme_id == "":
		return
	if not _cache.has(n):
		_cache[n] = _find("sfx", n)
	var s: AudioStream = _cache[n]
	if s == null:
		return
	var p := AudioStreamPlayer.new()
	p.stream = s
	p.volume_db = linear_to_db(volume_sfx) + db
	add_child(p)
	p.finished.connect(p.queue_free)
	p.play()

func play_music(id: String) -> void:
	var s := _find("music", "music_%d" % (randi() % 3 + 1))
	if s == null:
		music.stop()
		if OS.has_feature("web") and not Packs.has_music(id):    # the music pack is fetched in the background
			Packs.fetch_music(self, id, func(): if theme_id == id: play_music(id))
		return
	var tw := create_tween()
	if music.playing:
		tw.tween_property(music, "volume_db", -40.0, 0.8)
	tw.tween_callback(func():
		music.stream = s
		music.volume_db = -40.0
		music.play())
	tw.tween_property(music, "volume_db", linear_to_db(volume_music), 1.2)
