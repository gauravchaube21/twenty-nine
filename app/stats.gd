extends RefCounted

const Storage = preload("res://app/save.gd")
const PATH := "user://stats.json"

var totals := {"revision": 0, "levels": [{}, {}, {}, {}]}

func load_stats(snapshot: Dictionary) -> void:
	accept(Storage.read(PATH))
	if accept(snapshot):
		store()

func accept(candidate: Dictionary) -> bool:
	var rows: Variant = candidate.get("levels")
	var revision: Variant = candidate.get("revision")
	if not (revision is int or revision is float) or revision <= totals.revision:
		return false
	if not rows is Array or rows.size() != 4:
		return false
	for row in rows:
		if not row is Dictionary:
			return false
		for value in row.values():
			if not (value is float or value is int) or value < 0:
				return false
	totals = candidate.duplicate(true)
	return true

func record(level: int, events: Array) -> bool:
	var row: Dictionary = totals.levels[level]
	var changed := false
	for event in events:
		match event.type:
			"bid":
				if event.seat != 0:
					continue
				row.bids = int(row.get("bids", 0)) + 1
				row.best = maxi(int(row.get("best", 0)), int(event.value))
			"hand_end":
				row.hands = int(row.get("hands", 0)) + 1
			"match_end":
				row.matches = int(row.get("matches", 0)) + 1
				row.wins = int(row.get("wins", 0)) + int(event.winner == 0)
			_:
				continue
		changed = true
	if changed:
		totals.revision = int(totals.revision) + 1
	return changed

func store() -> bool:
	return Storage.write(PATH, totals)
