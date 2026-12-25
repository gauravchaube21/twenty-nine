extends RefCounted

const Style = preload("res://ui/screens/style.gd")

const STEPS := [
	{"title": "Card order", "prompt": "The order is J, 9, A, 10, K, Q, 8, 7. Tap the strongest heart.",
		"cards": ["Jh", "9h", "Ah", "10h", "Kh", "Qh", "8h", "7h"], "answer": "Jh",
		"success": "The jack beats every other heart."},
	{"title": "Card points", "prompt": "J is worth 3, 9 is worth 2, and A and 10 are worth 1 each. Tap a card worth 2.",
		"cards": ["Js", "9s", "As", "10s", "Ks"], "answer": "9s",
		"success": "The nine earns 2 points. K, Q, 8 and 7 earn zero."},
	{"title": "Bidding", "prompt": "You and North are partners. You get four cards before bidding. East bid 16. Raise to 17.",
		"cards": ["Jh", "9h", "Jc", "Ad"], "choices": ["Pass", "Bid 17"], "answer": "Bid 17",
		"success": "Your side needs 17 card points if you win the bid."},
	{"title": "Hidden trump", "prompt": "You won the bid. Choose hearts as trump. Everyone gets four more cards after trump is set.",
		"cards": ["Jh", "9h", "Jc", "Ad"], "choices": ["Hearts", "Clubs"], "answer": "Hearts",
		"success": "Hearts stay secret until someone asks. For now, the highest card of the led suit wins."},
	{"title": "Follow suit", "prompt": "East led 10♣. Play a club from your hand.",
		"lead": "10c", "cards": ["9h", "Jc", "Ad"], "answer": "Jc",
		"success": "You must follow the led suit whenever you can."},
	{"title": "Ask for trump", "prompt": "North led J♠. You have no spades. Ask to reveal trump.",
		"lead": "Js", "cards": ["9h", "Jc", "Ad"], "choices": ["Ask for trump"], "answer": "Ask for trump",
		"success": "Hearts are trump. Play a heart if you have one. It can beat the led spade."},
	{"title": "Marriage", "prompt": "Trump is hearts. Your side won a trick after the reveal. You still hold K♥ and Q♥. Declare marriage.",
		"cards": ["Kh", "Qh"], "choices": ["Declare marriage"], "answer": "Declare marriage",
		"success": "Your bidding target falls by 4, to a minimum of 16. For defenders, marriage raises it by 4, up to 28."},
	{"title": "Score with the sixes", "prompt": "Your side bid 17 and took 19. Which six records the game point?",
		"score": true, "choices": ["Red six  +1", "Black six  −1"], "answer": "Red six  +1",
		"success": "Made bids earn a point. Missed bids lose one. Reach +6 to win or −6 to lose the match."},
]

var index := 0
var solved := false

func build(body: VBoxContainer, style: Style, advance: Callable, finish: Callable, avail := 1600.0) -> void:
	var step: Dictionary = STEPS[index]
	# text and buttons on the left, big cards on the right (two rows of four when there are many)
	var split := style.row(40)
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(split)
	var left := style.column(16)
	var left_w := 560.0 if avail >= 1500.0 else 460.0
	left.custom_minimum_size.x = left_w
	split.add_child(left)
	var right := style.column(14)
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.alignment = BoxContainer.ALIGNMENT_CENTER
	split.add_child(right)

	var progress := style.label("Step %d of %d" % [index + 1, STEPS.size()], 34)
	progress.add_theme_color_override("font_color", style.skin.col("acc"))
	left.add_child(progress)
	left.add_child(style.label(step.title, 60, true))
	var prompt := style.label(step.prompt, 39)
	prompt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(prompt)

	var targets: Array[Button] = []
	var feedback := style.label("", 35)
	feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	feedback.custom_minimum_size.y = 150
	var controls := style.row()
	var next := style.button("Finish" if index == STEPS.size() - 1 else "Next", advance, true)
	next.disabled = true
	var choose := func(choice: String):
		if choice != step.answer:
			feedback.text = "Try again. " + step.prompt
			return
		solved = true
		feedback.text = step.success
		for target in targets:
			target.disabled = true
		next.disabled = false
		next.grab_focus()

	if step.has("choices"):
		var choices := style.column(12)
		for choice in step.choices:
			var pick := style.button(choice, choose.bind(choice))
			choices.add_child(pick)
			targets.append(pick)
		left.add_child(choices)
	left.add_child(feedback)

	# the cards: as large as the right half allows
	var items: Array = []
	if step.get("score", false):
		items = ["score_h", "score_s"]
	else:
		items = step.get("cards", []).duplicate()
	var count := items.size()
	var per_row := 4 if count > 5 else maxi(count, 1)
	var gap := 14.0
	var right_w := avail - left_w - 40.0 - 12.0
	var cw := minf(270.0, (right_w - gap * (per_row - 1) - 8.0 * per_row) / per_row)
	var size_ := Vector2(cw, cw * 1.46)
	if step.has("lead"):
		var lead := style.row(14)
		lead.alignment = BoxContainer.ALIGNMENT_CENTER
		var caption := style.label("Led card", 36)
		caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lead.add_child(caption)
		lead.add_child(style.picture(style.skin.faces.get(step.lead), size_ * 0.78))
		right.add_child(lead)
	var rows: Array[HBoxContainer] = []
	for i in range(count):
		if i % per_row == 0:
			var r := style.row(gap)
			r.alignment = BoxContainer.ALIGNMENT_CENTER
			rows.append(r)
			right.add_child(r)
		var item: String = items[i]
		if item.begins_with("score_"):
			var six := ScoreCard.new()
			six.setup(style.skin, item.substr(6))
			six.custom_minimum_size = size_
			six.set_count(1, false)
			rows.back().add_child(six)
			continue
		var face := style.picture(style.skin.faces.get(item), size_)
		if step.has("choices"):
			rows.back().add_child(face)
			continue
		var pick := style.button("", choose.bind(item))
		pick.accessibility_name = FaceBank.rank_of(item) + " of " + CoreName.suit_name(FaceBank.suit_of(item))
		pick.custom_minimum_size = size_ + Vector2(8, 8)
		pick.add_child(face)
		face.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_KEEP_SIZE, 4)
		rows.back().add_child(pick)
		targets.append(pick)

	var skip := style.button("Skip lesson", finish)
	controls.add_child(skip)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	controls.add_child(spacer)
	controls.add_child(next)
	left.add_child(controls)
	if solved:
		choose.call(step.answer)
	elif not targets.is_empty():
		targets[0].grab_focus.call_deferred()
