extends RefCounted

const PATH := "user://save.json"
const VERSION := 1
## A theme that was removed opens in its successor (a saved setting or match must never fail because its table is gone).
const RETIRED_THEMES := {"hadal": "limonaia"}

static func current_theme(id: String) -> String:
	return String(RETIRED_THEMES.get(id, id))

static func read(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var value: Variant = JSON.parse_string(file.get_as_text())
	return value if value is Dictionary else {}

static func write(path: String, data: Dictionary) -> bool:
	var temp := path + ".tmp"
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		return false
	var ok := file.store_string(JSON.stringify(data))
	file.close()
	return ok and DirAccess.rename_absolute(temp, path) == OK

static func load_match(themes: Array) -> Dictionary:
	var envelope := read(PATH)
	var payload: Variant = envelope.get("payload")
	if envelope.get("version") != VERSION or not payload is String:
		return {}
	# Verify the original JSON bytes before restoring typed rule state.
	if envelope.get("sha256") != payload.sha256_text():
		return {}
	var data: Variant = JSON.parse_string(payload)
	if not data is Dictionary or not data.get("game") is Dictionary:
		return {}
	data["theme"] = current_theme(String(data.get("theme", "")))
	var state: Dictionary = data.game
	var template := TwentyNine.new().to_dict()
	if state.get("version") != template.version or not themes.has(data.get("theme")):
		return {}
	if not data.get("level") is float or data.level != int(data.level) or int(data.level) not in [0, 1, 2, 3]:
		return {}
	for key in template:
		var expected := typeof(template[key])
		if not state.has(key) or typeof(state[key]) != (TYPE_FLOAT if expected == TYPE_INT else expected):
			return {}
	if data.get("rules") != state.rules or not data.get("ending") is Array:
		return {}
	if not state.rng_seed.is_valid_int() or not state.rng_state.is_valid_int():
		return {}
	for key in ["seed", "state"]:
		var number: Variant = data.get("ai", {}).get(key) if data.get("ai") is Dictionary else null
		if not number is String or not number.is_valid_int():
			return {}
	return data

static func store_match(data: Dictionary) -> bool:
	var payload := JSON.stringify(data)
	return write(PATH, {"version": VERSION, "payload": payload, "sha256": payload.sha256_text()})

static func clear_match() -> bool:
	return not FileAccess.file_exists(PATH) or DirAccess.remove_absolute(PATH) == OK
