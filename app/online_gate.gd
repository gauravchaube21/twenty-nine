extends RefCounted
## Whether playing with friends exists in this run: the Android app, or a debug run with --net-test. Never in the browser:
## the web export does not contain net/ or online/ at all, so nothing here may name them. Same rule as net/net.gd.

static func available() -> bool:
	if OS.has_feature("web"):
		return false
	return OS.get_name() == "Android" or (OS.is_debug_build() and "--net-test" in OS.get_cmdline_user_args())
