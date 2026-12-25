class_name CoreName
extends RefCounted
static func suit_name(s: String) -> String:
	return {"s": "Spades", "h": "Hearts", "d": "Diamonds", "c": "Clubs"}.get(s, s)
static func mode_name(m: String) -> String:
	return {"joker": "no trump (joker)", "reverse": "reverse", "seventh": "the seventh card", "single": "single hand"}.get(m, m)
