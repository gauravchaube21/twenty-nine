class_name PlayerNames
extends RefCounted
## Names the player gave to the three other seats (Settings > Player names). Stored with the settings, keyed by seat, so a name
## stays with the seat across themes and saved games. A blank entry means the current table's own name.

const MAX_CLUSTERS := 12
const SEAT_WORD := {0: "South", 1: "East", 2: "North", 3: "West"}
static var overrides: Dictionary = {}     # seat (int) -> String

static func load_from(values: Variant) -> void:
	overrides = {}
	if values is Dictionary:
		for key in values:
			var seat := int(str(key))
			if seat < 1 or seat > 3 or not values[key] is String:
				continue
			var v := validate(values[key])
			if v["ok"] and String(v["text"]) != "":
				overrides[seat] = v["text"]

static func to_values() -> Dictionary:
	var d := {}
	for seat in overrides:
		d[str(seat)] = overrides[seat]
	return d

## Number of user-perceived characters (grapheme clusters).
static func clusters(s: String) -> int:
	var ts := TextServerManager.get_primary_interface()
	var br: PackedInt32Array = ts.string_get_character_breaks(s) if ts != null else PackedInt32Array()
	return br.size() if br.size() > 0 else s.length()

static func _bad(code: int) -> bool:
	return (code < 0x20 and code != 0x09) or (code >= 0x7f and code <= 0x9f) or code == 0x2028 or code == 0x2029 \
		or code == 0x061C or code == 0x200E or code == 0x200F or (code >= 0x202A and code <= 0x202E) or (code >= 0x2066 and code <= 0x2069)

## {ok, text, error}: trims the ends, collapses runs of whitespace to one space, rejects control characters, directional
## overrides and line breaks, allows up to 12 grapheme clusters (never cut: too long is an error, so a paste never splits one).
static func validate(raw: String) -> Dictionary:
	for i in raw.length():
		if _bad(raw.unicode_at(i)):
			return {"ok": false, "text": raw, "error": "That name has characters that cannot be shown."}
	var parts := raw.replace("\t", " ").split(" ", false)
	var text := " ".join(parts)
	if clusters(text) > MAX_CLUSTERS:
		return {"ok": false, "text": text, "error": "Use at most %d characters." % MAX_CLUSTERS}
	return {"ok": true, "text": text, "error": ""}

## The plain display name of a seat: the player's name, else the table's.
static func display(seat: int, theme_default: String) -> String:
	return String(overrides.get(seat, theme_default))

## Name for results and history: add the seat when two display names coincide or one equals "You".
static func unique_suffix(seat: int, theme: GameTheme) -> String:
	if theme.rel(seat) == 0:
		return ""
	var word: String = SEAT_WORD[theme.rel(seat)]
	var mine := theme.seat_name(seat).to_lower()
	if mine == "you":
		return word
	for other in range(4):
		if other != seat and theme.rel(other) != 0 and theme.seat_name(other).to_lower() == mine:
			return word
	return ""

## "Otter" or "Otter (North)" fitted into `width` pixels: the suffix is kept, the name is ellipsized first.
static func fit(seat: int, theme: GameTheme, font: Font, size: int, width: float) -> String:
	var nm := theme.seat_name(seat)
	var suffix := unique_suffix(seat, theme)
	var tail := "" if suffix == "" else " (%s)" % suffix
	var s := nm + tail
	if font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x <= width:
		return s
	var chars := nm.length()
	while chars > 1:
		chars -= 1
		s = nm.substr(0, chars) + "…" + tail
		if font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x <= width:
			return s
	return nm.substr(0, 1) + "…" + tail

## Cuts `text` to at most `width` pixels at `size`, with an ellipsis, only between user-perceived characters (grapheme clusters).
static func ellipsize(text: String, font: Font, size: int, width: float) -> String:
	if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x <= width:
		return text
	var ts := TextServerManager.get_primary_interface()
	var breaks: PackedInt32Array = ts.string_get_character_breaks(text) if ts != null else PackedInt32Array()
	var ends: Array[int] = []
	for b in breaks:
		ends.append(b)
	if ends.is_empty():
		for i in range(1, text.length() + 1):
			ends.append(i)
	var best := ""
	for e in ends:
		var cand := text.substr(0, e) + "…"
		if font.get_string_size(cand, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x > width:
			break
		best = cand
	return best if best != "" else "…"

## The name of a seat for a row of the auction (ledger, holder panel, history): [name, suffix, font size].
## The seat word (" · East") is reserved first when two names coincide or one is "You", and is never cut. The name steps down from
## `size` to 30 by twos, then it is ellipsized at a grapheme boundary. The three parts are drawn separately, so text of another direction
## cannot reorder its neighbours.
static func fit_row(seat: int, theme: GameTheme, font: Font, size: int, width: float) -> Array:
	var nm := theme.seat_name(seat)
	var word := unique_suffix(seat, theme)
	var suffix := "" if word == "" else " · " + word
	var s := size
	while true:
		var room := width - (font.get_string_size(suffix, HORIZONTAL_ALIGNMENT_LEFT, -1, s).x if suffix != "" else 0.0)
		if font.get_string_size(nm, HORIZONTAL_ALIGNMENT_LEFT, -1, s).x <= room or s <= 30:
			return [ellipsize(nm, font, s, room), suffix, s]
		s = maxi(s - 2, 30)
	return [nm, suffix, s]

## The seat as one short phrase for a button or a bubble: the name, or the direction when the name would be ambiguous.
static func short_label(seat: int, theme: GameTheme) -> String:
	var word := unique_suffix(seat, theme)
	return word if word != "" else theme.seat_name(seat)
