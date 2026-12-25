class_name SvgPath
extends RefCounted
## Tiny SVG path flattener (M L H V C S Z, absolute and relative): enough for the pip shapes.

const SUITS := {
	"h": "M50 88C20 62 6 46 6 28 6 12 18 4 30 4c9 0 16 5 20 13C54 9 61 4 70 4c12 0 24 8 24 24 0 18-14 34-44 60z",
	"d": "M50 2 88 50 50 98 12 50z",
	"s": "M50 3C70 28 94 42 94 62c0 14-10 21-21 21-7 0-13-3-17-8 1 9 4 16 10 22H34c6-6 9-13 10-22-4 5-10 8-17 8C16 83 6 76 6 62 6 42 30 28 50 3z",
	"c": "M50 4c13 0 22 9 22 21 0 6-2 11-6 15 3-1 5-2 9-2 12 0 21 9 21 21s-9 21-21 21c-8 0-15-4-19-11 1 11 4 19 11 28H33c7-9 10-17 11-28-4 7-11 11-19 11C13 80 4 71 4 59s9-21 21-21c4 0 6 1 9 2-4-4-6-9-6-15C28 13 37 4 50 4z",
}
static var _cache := {}

static func suit_polygon(suit: String) -> PackedVector2Array:
	if not _cache.has(suit):
		_cache[suit] = flatten(SUITS[suit])
	return _cache[suit]

static func _tokens(d: String) -> Array:
	var out := []
	var re := RegEx.new()
	re.compile("[MmLlHhVvCcSsZz]|-?\\d*\\.?\\d+")
	for m in re.search_all(d):
		out.append(m.get_string())
	return out

static func flatten(d: String) -> PackedVector2Array:
	var t := _tokens(d)
	var pts := PackedVector2Array()
	var i := 0
	var cur := Vector2.ZERO
	var start := Vector2.ZERO
	var last_c2 := Vector2.ZERO
	var cmd := ""
	var prev_cubic := false
	while i < t.size():
		var tk: String = t[i]
		if tk.length() == 1 and "MmLlHhVvCcSsZz".contains(tk):
			cmd = tk
			i += 1
			if cmd == "Z" or cmd == "z":
				cur = start
				continue
		var rel := cmd == cmd.to_lower()
		var c := cmd.to_upper()
		match c:
			"M":
				var p := Vector2(float(t[i]), float(t[i + 1]))
				i += 2
				if rel: p += cur
				cur = p
				start = p
				pts.append(p)
				cmd = "l" if rel else "L"
				prev_cubic = false
			"L":
				var p := Vector2(float(t[i]), float(t[i + 1]))
				i += 2
				if rel: p += cur
				cur = p
				pts.append(p)
				prev_cubic = false
			"H":
				var x := float(t[i]); i += 1
				cur = Vector2((cur.x + x) if rel else x, cur.y)
				pts.append(cur)
				prev_cubic = false
			"V":
				var y := float(t[i]); i += 1
				cur = Vector2(cur.x, (cur.y + y) if rel else y)
				pts.append(cur)
				prev_cubic = false
			"C", "S":
				var c1: Vector2
				if c == "C":
					c1 = Vector2(float(t[i]), float(t[i + 1]))
					i += 2
					if rel: c1 += cur
				else:
					c1 = cur + (cur - last_c2) if prev_cubic else cur
				var c2 := Vector2(float(t[i]), float(t[i + 1]))
				var p2 := Vector2(float(t[i + 2]), float(t[i + 3]))
				i += 4
				if rel:
					c2 += cur
					p2 += cur
				for k in range(1, 15):
					var u := k / 14.0
					pts.append(cur.bezier_interpolate(c1, c2, p2, u))
				last_c2 = c2
				cur = p2
				prev_cubic = true
			_:
				i += 1
	return pts
