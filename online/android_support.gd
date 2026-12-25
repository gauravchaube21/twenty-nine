extends RefCounted
## What a phone needs while friends are found and the table runs (Android only, a no-op elsewhere):
## a Wi-Fi multicast lock while searching or while a lobby is open, and a screen that stays on during a session.
## Written against the Godot 4.8 AndroidRuntime / JavaClassWrapper API; NOT run on a device yet (no phone available to the builder).

var _lock: Object = null
var _held := false
var _screen_on := false


static func on_android() -> bool:
	return OS.get_name() == "Android"


func hold_multicast(on: bool) -> void:
	if on == _held or not on_android():
		_held = on if not on_android() else _held
		return
	if on:
		if _lock == null:
			var runtime := Engine.get_singleton("AndroidRuntime") if Engine.has_singleton("AndroidRuntime") else null
			if runtime == null:
				return
			var activity: Object = runtime.getActivity()
			var wifi: Object = activity.getApplicationContext().getSystemService("wifi") if activity != null else null
			if wifi == null:
				push_warning("No Wi-Fi manager: multicast lock not taken")
				return
			_lock = wifi.createMulticastLock("twentynine")
			if _lock != null:
				_lock.setReferenceCounted(false)
		if _lock != null:
			_lock.acquire()
			_held = true
	else:
		if _lock != null and _held:
			_lock.release()
		_held = false


func keep_screen_on(on: bool) -> void:
	if on != _screen_on:
		_screen_on = on
		DisplayServer.screen_set_keep_on(on)


func release_all() -> void:
	hold_multicast(false)
	keep_screen_on(false)
