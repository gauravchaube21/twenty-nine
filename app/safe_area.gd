class_name SafeArea
extends RefCounted
## The operating system's safe rectangle (cutouts, system bars) in the pixels of the viewport: the table, the home screen and every
## panel are laid out inside it. Debug: `--fake-safe L,T,R,B` pretends a cutout (design units of the viewport's height; 1 unit = height / 1080).

static func rect(vp: Viewport, win: Window) -> Rect2:
	var vs := vp.get_visible_rect().size
	var args := OS.get_cmdline_user_args()
	var at := args.find("--fake-safe")
	if at >= 0 and at + 1 < args.size():
		var p := args[at + 1].split(",")
		if p.size() == 4:
			var u := vs.y / 1080.0
			var l := float(p[0]) * u
			var t := float(p[1]) * u
			var r := float(p[2]) * u
			var b := float(p[3]) * u
			return Rect2(Vector2(l, t), vs - Vector2(l + r, t + b))
	var scr := DisplayServer.screen_get_size()
	var sa := DisplayServer.get_display_safe_area()
	if sa.size == Vector2i.ZERO or scr == Vector2i.ZERO:
		return Rect2(Vector2.ZERO, vs)
	var wsz := Vector2(win.size)
	var kx := vs.x / maxf(wsz.x, 1.0)
	var ky := vs.y / maxf(wsz.y, 1.0)
	var l2 := maxf(sa.position.x - win.position.x, 0.0) * kx
	var t2 := maxf(sa.position.y - win.position.y, 0.0) * ky
	var r2 := maxf((win.position.x + wsz.x) - (sa.position.x + sa.size.x), 0.0) * kx
	var b2 := maxf((win.position.y + wsz.y) - (sa.position.y + sa.size.y), 0.0) * ky
	return Rect2(Vector2(l2, t2), vs - Vector2(l2 + r2, t2 + b2))
