extends RefCounted


static func events(source: Array[Dictionary], seat: int) -> Array[Dictionary]:
	var filtered: Array[Dictionary] = []
	for event: Dictionary in source:
		match event.type:
			"deal":
				var packet := {
					"type": "deal", "seat": event.seat, "round": event.round,
					"count": event.cards.size(),
				}
				if event.seat == seat:
					packet["cards"] = event.cards.duplicate()
				filtered.append(packet)
			"trump_set":
				filtered.append({"type": "trump_set", "seat": event.seat})
			"hand_start", "turn", "bid", "pass", "bid_won", "double", "redouble", "single", \
			"play", "ask", "reveal", "marriage", "trick_won", "redeal", "hand_end", "match_end":
				filtered.append(event.duplicate(true))
	return filtered
