class_name CoreLoader
extends RefCounted
## Thin wrapper over the rules engine (core/, WP A) so the app has one place that touches it.

static func make_game():
	return TwentyNine.new()

static func default_rules() -> Dictionary:
	return TwentyNine.default_rules()

static func ai_choose(view: Dictionary, legal: Array, level: int, rng: RandomNumberGenerator) -> Dictionary:
	return TwentyNineAI.choose(view, legal, level, rng)
