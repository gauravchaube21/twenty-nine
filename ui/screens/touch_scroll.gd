extends RefCounted
## Lets a finger scroll a page. Buttons and panels stop pointer events by default, so a swipe that begins on one of them (nearly the whole
## page) never reached the ScrollContainer around it: the wheel worked, the finger did not. With "pass" they still react to a tap, and the
## container takes over as soon as the finger moves further than the dead zone (it then cancels the press).

const DEAD_ZONE := 24

static func enable(scroll: ScrollContainer) -> void:
	scroll.scroll_deadzone = DEAD_ZONE
	for child in scroll.get_children():
		_watch(child)
	scroll.child_entered_tree.connect(_watch)


static func _watch(node: Node) -> void:
	var item := node as Control
	if item != null and not item is ScrollBar and item.mouse_filter == Control.MOUSE_FILTER_STOP:
		item.mouse_filter = Control.MOUSE_FILTER_PASS
	if not node.child_entered_tree.is_connected(_watch):
		node.child_entered_tree.connect(_watch)      # rows that are added later (tables found nearby, people in the lobby)
	for child in node.get_children():
		_watch(child)
