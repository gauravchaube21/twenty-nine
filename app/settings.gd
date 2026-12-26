extends RefCounted

const Storage = preload("res://app/save.gd")
const PATH := "user://settings.json"
const SPEEDS := ["Calm", "Normal", "Fast"]
const DURATIONS := [1.35, 1.0, 0.6]
const DEFAULTS := {
	"music": 0.6, "effects": 1.0, "speed": 1, "large_indices": false,
	"left_buttons": false, "reduced_motion": false, "theme": "", "level": 1, "names": {}, "player_name": "", "table_key": "",
	"rules": {},       # the house rules of the last game started from New game (shell.gd remembered_rules)
}

var values: Dictionary = DEFAULTS.duplicate()

func load_settings() -> void:
	var saved := Storage.read(PATH)
	for key in DEFAULTS:
		var value: Variant = saved.get(key)
		var fallback: Variant = DEFAULTS[key]
		if fallback is float and value is float:
			values[key] = clampf(value, 0.0, 1.0)
		elif fallback is int and value is float:
			values[key] = clampi(int(value), 0, 2 if key == "speed" else 3)
		elif typeof(value) == typeof(fallback):
			values[key] = value
	values["theme"] = Storage.current_theme(String(values.get("theme", "")))
	PlayerNames.load_from(values.get("names"))
	values["names"] = PlayerNames.to_values()

func store() -> bool:
	values["names"] = PlayerNames.to_values()
	return Storage.write(PATH, values)

func apply_audio() -> void:
	Audio.volume_music = values.music
	Audio.volume_sfx = values.effects
	Audio.music.volume_db = linear_to_db(values.music)

func duration() -> float:
	return DURATIONS[values.speed] * (0.32 if values.reduced_motion else 1.0)
