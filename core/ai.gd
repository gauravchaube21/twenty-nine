class_name TwentyNineAI
extends RefCounted

const Game = preload("res://core/game.gd")
const DEFAULT_BUDGET_MS := 150.0
const HARD_LIMIT_MS := 6.0
const EXPERT_LIMIT_MS := 60.0
const MIN_SAMPLES := 12
const MAX_SAMPLES := 40
const MAX_ENDGAME_DEALS := 36


static func choose(view: Dictionary, legal: Array, level: int, rng: RandomNumberGenerator,
		budget_ms: float = DEFAULT_BUDGET_MS) -> Dictionary:
	var started := Time.get_ticks_usec()
	if legal.is_empty():
		return {}
	if legal.size() == 1:
		return legal[0]
	match view.phase:
		"auction":
			return _bid(view, legal, level)
		"trump":
			return _pick_trump(view, legal, level)
		"single":
			var limit := HARD_LIMIT_MS if level == 2 else EXPERT_LIMIT_MS
			var deadline := started + int(minf(limit, budget_ms) * 1000.0)
			return legal[1] if _can_sweep(view, level, rng, deadline) else legal[0]
		"double", "redouble":
			return _wager(view, legal, level)
	if view.solo >= 0:
		return _single_play(view, legal)
	for action: Dictionary in legal:
		if action.type == "marriage":
			var bidding_side: bool = view.seat % 2 == view.bidder % 2
			if (view.target > 16 if bidding_side else view.target < 28):
				return action
			legal = legal.duplicate()
			legal.erase(action)
			break
	if legal.size() == 1:
		return legal[0]
	if level == 0:
		return _easy(view, legal, rng)
	if level == 1:
		var public_view := view.duplicate()
		public_view["seen"] = _seen(view)
		return _medium(public_view, legal)
	var ranked := _rank_plays(view, legal)
	if budget_ms <= 0.0:
		return ranked[0].action
	if level == 2:
		var deadline := started + int(minf(HARD_LIMIT_MS, budget_ms) * 1000.0)
		if view.trump.revealed and view.hand.size() <= 2:
			return _counted_endgame(view, ranked, deadline)
		if ranked[0].value - ranked[1].value < 2.0 and (view.trick.is_empty()
				or not view.trump.revealed or _trick_pips(view.trick) >= 3):
			return _search(view, ranked, rng, deadline, false)
		return ranked[0].action
	return _search(view, ranked, rng, started + int(minf(budget_ms, EXPERT_LIMIT_MS) * 1000.0), true)


# High cards in a long suit are better evidence than the same raw points spread thinly.
static func _hand_power(hand: Array) -> float:
	var value := 0.0
	for card: String in hand:
		match Game.rank_of(card):
			7: value += 3.2
			6: value += 1.65
			5: value += 0.65
			4: value += 0.25
	var best_suit := 0.0
	for suit: String in Game.SUITS:
		var length := Game._in_suit(hand, suit).size()
		var control := 1.25 if "J" + suit in hand else (0.6 if "9" + suit in hand else 0.0)
		var bonus := maxf(0, length - 1) * (0.68 + control * 0.45)
		if "J" + suit in hand and "9" + suit in hand:
			bonus += 0.65
		if "K" + suit in hand and "Q" + suit in hand:
			bonus += 0.5
		best_suit = maxf(best_suit, bonus)
	return value + best_suit


static func _bid(v: Dictionary, actions: Array, level: int) -> Dictionary:
	var pass_action: Dictionary = actions[0]
	if actions.size() == 1:
		return pass_action
	var hand: Array = v.hand
	var power := _hand_power(hand)
	var ceiling := 0.0
	match level:
		0:
			# Beginners often count face values and overrate a hand full of loose points.
			var pips := 0
			for card: String in hand:
				pips += Game.card_points(card)
			ceiling = 14.0 + pips * 0.69
		1:
			ceiling = 13.6 + power * 0.6
		_:
			var partner: int = (v.seat + 2) % 4
			# Raise on repeatable winners or useful trump length. Loose aces and
			# tens are points to protect, and a bare nine may never win a trick.
			var support := 0.0
			for suit: String in Game.SUITS:
				var length := Game._in_suit(hand, suit).size()
				var strength := maxf(0, length - 1) * 0.65
				if "J" + suit in hand:
					strength += 0.55 * length
				if "9" + suit in hand and length >= 2:
					strength += 0.65 if "J" + suit in hand else 0.35
				support = maxf(support, strength)
			ceiling = 13.5 + (power + support) * 0.54
			if v.bid >= 17:
				ceiling -= 0.55
			if v.rules.last_trick:
				ceiling += 0.35
			if v.bids[partner] > 0:
				if v.bidder == partner:
					return pass_action
				ceiling += minf(1.0, (v.bids[partner] - 15) * 0.4)
			elif v.bidder >= 0:
				ceiling -= 0.25
			var score: int = v.score[v.seat % 2]
			if score <= -5:
				ceiling -= 0.6
			elif score >= 5:
				ceiling += 0.25
	return actions[1] if actions[1].value <= floori(ceiling) else pass_action


static func _pick_trump(v: Dictionary, actions: Array, level: int) -> Dictionary:
	var best: Dictionary = actions[0]
	var best_value := -INF
	for action: Dictionary in actions:
		var value := -INF
		if action.mode == "suit":
			var suit: String = action.suit
			var suited := Game._in_suit(v.hand, suit)
			var length_weight := 2.55 if level >= 2 else (1.45 if level == 0 else 2.25)
			value = suited.size() * length_weight
			for card: String in suited:
				if level == 0:
					value += Game.card_points(card) * 1.15
				else:
					match Game.rank_of(card):
						7: value += 2.55
						6: value += 1.35
						5: value += 0.45
			if level >= 2 and "K" + suit in suited and "Q" + suit in suited:
				value += 1.35
			if level >= 2 and "J" + suit in suited:
				value += 0.65 * suited.size()
		elif action.mode == "seventh":
			value = 3.8 if level == 0 else 3.65
		elif action.mode == "joker":
			value = 1.4
			for suit: String in Game.SUITS:
				if "J" + suit in v.hand:
					value += 1.25
		elif action.mode == "reverse":
			value = 0.0
			for suit: String in Game.SUITS:
				value += (2.6 if "7" + suit in v.hand else 0.0) + (0.6 if "8" + suit in v.hand else 0.0)
		if value > best_value:
			best = action
			best_value = value
	return best


static func _can_sweep(v: Dictionary, level: int, rng: RandomNumberGenerator, deadline: int) -> bool:
	var hand: Array = v.hand.duplicate()
	if v.trump.get("mode") == "seventh" and v.trump.get("card", "") != "":
		hand.append(v.trump.card)
	var broken_runs := {}
	for suit: String in Game.SUITS:
		var ranks: Array[int] = []
		for rank in range(7, -1, -1):
			if Game.RANKS[rank] + suit in hand:
				ranks.append(rank)
		if ranks.is_empty():
			continue
		# A missing jack can stop the first lead unless it sits out with the partner.
		if ranks[0] != 7:
			return false
		if ranks.back() != 8 - ranks.size():
			broken_runs[suit] = ranks
	if broken_runs.is_empty():
		return true
	if level < 2:
		return false

	var required := 0.90
	if v.rules.single_points == 6:
		var side: int = v.seat % 2
		if v.score[side] <= 0:
			required += 0.05 # A loss ends the match.
		if v.score[side] >= 0 and v.score[side] < v.score[1 - side]:
			required -= 0.05 # A sweep clinches a match we are trailing.
	var samples := 24 if level == 2 else 64
	var allowed_losses := samples - ceili(samples * required)
	var available := Game.deck()
	for card: String in hand:
		available.erase(card)
	var completed := 0
	var losses := 0
	for _attempt in range(samples * 2):
		if Time.get_ticks_usec() >= deadline:
			return false
		_shuffle(available, rng)
		var first := available.slice(0, 8)
		var second := available.slice(8, 16)
		var sitting_out := available.slice(16)
		if Game.deal_rejection(first) != "" or Game.deal_rejection(second) != "" \
				or Game.deal_rejection(sitting_out) != "":
			continue
		completed += 1
		if _has_stopper(first, broken_runs) or _has_stopper(second, broken_runs):
			losses += 1
			if losses > allowed_losses:
				return false
		if completed == samples:
			return true
	return false


static func _has_stopper(defender: Array, broken_runs: Dictionary) -> bool:
	# Test descending leads against a defender who keeps their highest card
	# until it can win. Ignore any discards that could shorten their holding.
	for suit: String in broken_runs:
		var cards := Game._in_suit(defender, suit)
		if cards.is_empty():
			continue
		var leads: Array = broken_runs[suit]
		var lowest_lead: int = leads[mini(cards.size(), leads.size()) - 1]
		for card: String in cards:
			if Game.rank_of(card) > lowest_lead:
				return true
	return false


static func _single_play(v: Dictionary, actions: Array) -> Dictionary:
	var best: Dictionary = actions[0]
	var best_value := -INF
	var acting_solo: bool = v.seat == v.solo
	var led := "" if v.trick.is_empty() else Game.suit_of(v.trick[0].card)
	if not acting_solo and Game.suit_of(best.card) == led:
		var lead_rank := Game.rank_of(v.trick[0].card)
		for action: Dictionary in actions:
			var rank := Game.rank_of(action.card)
			# One winning card is enough. Otherwise keep the highest follower.
			var value := (8 if rank > lead_rank else 0) - rank
			if value > best_value:
				best = action
				best_value = value
		return best

	var seen := _seen(v)
	var unknown: Array = []
	for card: String in Game.deck():
		if not seen.has(card):
			unknown.append(card)
	for suit: String in Game.SUITS:
		var held := Game._in_suit(v.hand, suit)
		if held.is_empty():
			continue
		var unseen := Game._in_suit(unknown, suit)
		if acting_solo:
			held.sort_custom(func(a: String, b: String) -> bool: return Game.rank_of(a) > Game.rank_of(b))
			var left: int = (v.solo + 1) % 4
			var right: int = (v.solo + 3) % 4
			if suit in v.voids[left] and suit in v.voids[right]:
				unseen.clear()
			var safe_rank := -1 if unseen.is_empty() else Game.rank_of(unseen.back())
			var top := Game.rank_of(held[0])
			var value := 0.0
			for card: String in held:
				if Game.rank_of(card) > safe_rank:
					value += 8.0
			for card: String in unseen:
				if Game.rank_of(card) > top:
					value -= 1.0
			if value > best_value:
				best = {"type": "play", "card": held[0]}
				best_value = value
		else:
			var before := _stopper_value(held, unseen)
			for card: String in held:
				var remaining := held.duplicate()
				remaining.erase(card)
				var value := _stopper_value(remaining, unseen) - before - Game.rank_of(card) * 0.01
				if value > best_value:
					best = {"type": "play", "card": card}
					best_value = value
	return best


static func _stopper_value(held: Array, unseen: Array) -> float:
	var high := -1
	for card: String in held:
		high = maxi(high, Game.rank_of(card))
	var lower := 0
	for card: String in unseen:
		lower += int(Game.rank_of(card) < high)
	# Length keeps the high card from being forced out on an earlier lead.
	return float(lower * held.size()) / (1 + unseen.size() - lower)


static func _wager(v: Dictionary, actions: Array, level: int) -> Dictionary:
	var power := _hand_power(v.hand)
	var threshold := 8.5 if v.phase == "double" else 10.1
	if v.phase == "double":
		threshold -= (v.bid - 16) * 0.8
	if level >= 2:
		var partner: int = (v.seat + 2) % 4
		var contract_score: int = v.score[v.bidder % 2]
		if v.bids[partner] > 0:
			threshold -= 0.8
		if v.phase == "double":
			threshold -= 1.7
			if contract_score == 4:
				threshold += 1.4
			elif contract_score == -4:
				threshold -= 1.0
		else:
			threshold += (v.bid - 16) * 0.55
			if contract_score == 2 or contract_score == 3:
				threshold -= 1.2
			elif contract_score == -3 or contract_score == -2:
				threshold += 1.2
	return actions[1] if power >= threshold else actions[0]


static func _easy(v: Dictionary, actions: Array, rng: RandomNumberGenerator) -> Dictionary:
	var plays: Array[Dictionary] = []
	var ask: Dictionary = {}
	for action: Dictionary in actions:
		if action.type == "ask":
			ask = action
		else:
			plays.append(action)
	if plays.is_empty():
		return ask
	var trump: String = v.trump.get("suit", "") if v.trump.revealed else ""
	var reverse: bool = v.trump.revealed and v.trump.get("mode") == "reverse"
	var current := -1 if v.trick.is_empty() else Game.trick_winner(v.trick, trump, reverse)
	if not ask.is_empty() and current % 2 != v.seat % 2 and rng.randf() < 0.60:
		return ask
	if not ask.is_empty() and v.hand.size() <= 2 and rng.randf() < 0.75:
		return ask
	var best := plays[0]
	var best_value := -INF
	for action: Dictionary in plays:
		var card: String = action.card
		var rank := Game.rank_of(card)
		if reverse:
			rank = 7 - rank
		var pips := Game.card_points(card)
		var value: float
		if current < 0:
			value = rank * 0.65
		elif current % 2 == v.seat % 2:
			value = pips * 1.45 - rank * 0.18
		elif _takes(v.trick, v.seat, card, trump, reverse):
			value = 6.0 + rank * 0.35
		else:
			value = -pips * 2.5 - rank * 0.20
		value += rng.randf_range(-1.3, 1.3)
		if value > best_value:
			best_value = value
			best = action
	return best


static func _takes(trick: Array, seat: int, card: String, trump: String, reverse: bool) -> bool:
	var changed := trick.duplicate()
	changed.append({"seat": seat, "card": card})
	return Game.trick_winner(changed, trump, reverse) == seat


static func _trick_pips(trick: Array) -> int:
	var total := 0
	for play: Dictionary in trick:
		total += Game.card_points(play.card)
	return total


static func _trick_strength(card: String, led: String, trump: String, reverse: bool) -> int:
	var suit := Game.suit_of(card)
	if suit != led and suit != trump:
		return -1
	var rank := Game.rank_of(card)
	return (7 - rank if reverse else rank) + (8 if suit == trump else 0)


static func _medium(v: Dictionary, actions: Array) -> Dictionary:
	var best: Dictionary = actions[0]
	var best_value := -INF
	var seat: int = v.seat
	var live: bool = v.trump.revealed
	var trump: String = v.trump.get("suit", "") if live else ""
	var reverse: bool = live and v.trump.get("mode") == "reverse"
	var trick: Array = v.trick
	var pips := _trick_pips(trick)
	var winner := -1 if trick.is_empty() else Game.trick_winner(trick, trump, reverse)
	var led := "" if trick.is_empty() else Game.suit_of(trick[0].card)
	var winning_strength := -1
	for play: Dictionary in trick:
		if play.seat == winner:
			winning_strength = _trick_strength(play.card, led, trump, reverse)
			break
	var partner_winning := winner >= 0 and winner % 2 == seat % 2
	var late := trick.size() == (3 if v.get("solo", -1) < 0 else 2)
	for action: Dictionary in actions:
		var value: float
		if action.type == "marriage":
			return action
		if action.type == "ask":
			value = (0.0 if partner_winning else 0.9 + pips * 0.25)
			var known: String = v.trump.get("suit", "")
			if known != "":
				value -= 1.5 if Game._in_suit(v.hand, known).is_empty() else -1.0
			if v.hand.size() <= 2:
				value += 2.0
		else:
			var card: String = action.card
			var suit := Game.suit_of(card)
			var rank := Game.rank_of(card)
			if reverse:
				rank = 7 - rank
			var card_pips := Game.card_points(card)
			var cost := rank * 0.17 + (0.9 if suit == trump else 0.0)
			if trick.is_empty():
				value = 0.8 * rank - cost
				if rank == 6 and Game.RANKS[7 if not reverse else 0] + suit not in v.get("seen", []):
					value -= 1.5
			elif partner_winning:
				value = card_pips * (1.8 if late else 1.15) - cost
				if _trick_strength(card, led, trump, reverse) > winning_strength:
					value -= 0.9
			elif _trick_strength(card, led, trump, reverse) > winning_strength:
				value = 3.0 + pips * 0.4 - cost
				if not late and rank == 7:
					value += 0.75
			else:
				value = -1.8 * card_pips - cost
		if value > best_value:
			best = action
			best_value = value
	return best


static func _seen(v: Dictionary) -> Dictionary:
	var seen := {}
	for card: String in v.hand:
		seen[card] = true
	for entry: Dictionary in v.history:
		for play: Dictionary in entry.cards:
			seen[play.card] = true
	for play: Dictionary in v.trick:
		seen[play.card] = true
	var indicator: String = v.trump.get("card", "")
	if indicator != "" and v.bidder == v.seat:
		seen[indicator] = true
	return seen


static func _rank_plays(v: Dictionary, actions: Array) -> Array[Dictionary]:
	var seen := _seen(v)
	v = v.duplicate()
	v["indicator_outstanding"] = v.trump.get("mode") == "seventh" \
		and not seen.has(v.trump.get("card", ""))
	var unknown := {}
	for card: String in Game.deck():
		if not seen.has(card):
			var suit := Game.suit_of(card)
			if not unknown.has(suit):
				unknown[suit] = []
			unknown[suit].append(card)
	var trump: String = v.trump.get("suit", "") if v.trump.revealed else ""
	var reverse: bool = v.trump.revealed and v.trump.get("mode") == "reverse"
	var ranked: Array[Dictionary] = []
	for action: Dictionary in actions:
		var value := _ask_value(v, unknown) if action.type == "ask" \
			else _play_value(v, action.card, unknown, trump, reverse)
		ranked.append({"action": action, "value": value})
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.value > b.value)
	return ranked


static func _ask_value(v: Dictionary, unknown: Dictionary) -> float:
	var self_seat: int = v.seat
	var winner := Game.trick_winner(v.trick, "", false)
	var have_contract: bool = self_seat % 2 == v.bidder % 2
	var known: String = v.trump.get("suit", "")
	var best := -INF
	var likelihood := 0.0
	var weighted := 0.0
	for suit: String in Game.SUITS:
		if known != "" and known != suit:
			continue
		var plays := Game._in_suit(v.hand, suit)
		if v.trump.get("mode") == "seventh" and v.trump.get("card", "") != "" and suit == known:
			plays.append(v.trump.card)
		if plays.is_empty():
			plays.assign(v.hand)
		var options := -INF
		for card: String in plays:
			options = maxf(options, _play_value(v, card, unknown, suit, false))
		var weight: float = 1.0 + unknown.get(suit, []).size()
		if suit in v.voids[v.bidder] and v.bidder != self_seat:
			weight *= 0.3
		weighted += options * weight
		likelihood += weight
		best = maxf(best, options)
	if v.trump.get("mode") in ["joker", "reverse"]:
		best = -INF
		for card: String in v.hand:
			best = maxf(best, _play_value(v, card, unknown, "", v.trump.mode == "reverse"))
	var value := best if v.trump.has("mode") else weighted / maxf(1.0, likelihood)
	if not have_contract:
		value += 0.65 # Information is worth more to the defenders.
	if winner % 2 == self_seat % 2:
		value -= 0.65
	value -= 0.45 # Revealing may also make an opponent's overtrump effective.
	if known != "":
		var trumps := Game._in_suit(v.hand, known)
		if v.trump.mode == "seventh":
			trumps.append(v.trump.card)
		var outstanding: Array = unknown.get(known, [])
		if trumps.size() >= 3 and (outstanding.is_empty() or trumps.any(func(held: String) -> bool:
			return Game.rank_of(held) > Game.rank_of(outstanding.back())
		)):
			value += 0.9 # Reveal a long, established trump suit while there is time to use it.
	if v.history.size() >= 4:
		# An unrevealed hand can be annulled. Secure an already favorable
		# result, or keep the option to escape a lost hand.
		var contract: int = v.bidder % 2
		var bid_reached: bool = v.points[contract] >= v.target
		var bid_set: bool = v.points[1 - contract] > 28 + int(v.rules.last_trick) - v.target
		var won := bid_reached if have_contract else bid_set
		var lost := bid_set if have_contract else bid_reached
		if won:
			value += 4.0
		elif lost:
			value -= 4.0
		elif v.history.size() >= 6 and have_contract:
			value += 1.2
	return value


static func _play_value(v: Dictionary, card: String, unknown: Dictionary, trump: String,
		reverse: bool) -> float:
	var seat: int = v.seat
	var plays: Array = v.trick.duplicate()
	plays.append({"seat": seat, "card": card})
	var winner := Game.trick_winner(plays, trump, reverse)
	var led := Game.suit_of(plays[0].card)
	var winning: String = ""
	for play: Dictionary in plays:
		if play.seat == winner:
			winning = play.card
			break
	var best_suit := Game.suit_of(winning)
	var win_rank := Game.rank_of(winning)
	var probability := float(winner % 2 == seat % 2)
	var remaining := (4 if v.solo < 0 else 3) - plays.size()
	var follow_pips := 0.0
	var left: Array = unknown.get(led, [])
	for unseen: String in left:
		follow_pips += Game.card_points(unseen)
	follow_pips /= maxf(1.0, left.size())
	var pot := float(_trick_pips(v.trick) + Game.card_points(card))
	var next := seat
	for i in range(remaining):
		next = (next + 1) % 4
		if v.solo >= 0 and next == (v.solo + 2) % 4:
			next = (next + 1) % 4
		var void_chance := _void_chance(v, next, led, left)
		pot += lerpf(follow_pips, 0.45, void_chance)
		var can_beat := 0.0
		if best_suit == led:
			can_beat = _higher_chance(v, next, led, win_rank, reverse, unknown)
		if trump != "" and trump != led:
			var beat_trumps := _higher_chance(v, next, trump, win_rank, reverse, unknown) \
				if best_suit == trump else 1.0 - _void_chance(v, next, trump, unknown.get(trump, []))
			can_beat += (1.0 - can_beat) * void_chance * beat_trumps
		elif trump == "" and not v.trump.revealed and v.solo < 0 \
				and v.trump.get("mode") not in ["joker", "reverse"]:
			var possible_trump: String = v.trump.get("suit", "")
			var ruff := 0.0
			for suit: String in Game.SUITS:
				if suit == led or suit in v.voids[next]:
					continue
				if possible_trump != "" and possible_trump != suit:
					continue
				var suit_chance := 1.0 - _void_chance(v, next, suit, unknown.get(suit, []))
				ruff += suit_chance * (0.20 if possible_trump == "" else 0.65)
			can_beat += (1.0 - can_beat) * void_chance * ruff
		if next % 2 == seat % 2:
			probability += (1.0 - probability) * can_beat * 0.83
		else:
			probability *= 1.0 - can_beat
	var suit := Game.suit_of(card)
	var rank := Game.rank_of(card)
	var higher := 0
	for unseen: String in unknown.get(suit, []):
		var other_rank := Game.rank_of(unseen)
		if (other_rank < rank if reverse else other_rank > rank):
			higher += 1
	var pips := Game.card_points(card)
	var strength := (7 - rank if reverse else rank) / 7.0
	var control_cost := 0.85 * strength + (0.65 + 0.80 * strength) / (higher + 1.0)
	if suit == trump:
		control_cost += 0.9 + 1.0 * strength
	if not v.paired and suit == v.trump.get("suit", "") and rank in [2, 3]:
		var mate: String = ("K" if rank == 2 else "Q") + suit
		if mate in v.hand:
			control_cost += 2.5
	var progress := minf(1.0, (v.hand.size() - 1) * 0.55)
	var lead_value := 1.0
	if v.solo >= 0:
		lead_value = 5.0
	# Feeding a point card is best when the partnership can keep the trick.
	# Holding back a promoted winner pays even when its face value is low.
	var value := probability * (pot * 1.55 + lead_value) - pips * 1.05 - control_cost * progress
	if not v.trick.is_empty() and winner == seat and higher == 0 and suit != trump:
		value += 0.5 * probability * progress # Use a side-suit winner before it can be ruffed.
	if suit != trump and higher > 0 and Game._in_suit(v.hand, suit).size() == 1:
		if trump != "" and not Game._in_suit(v.hand, trump).is_empty():
			value += 0.8 * progress # A singleton creates a useful ruff later.
		elif v.trick.is_empty():
			value += 0.35 * progress
	if v.trick.is_empty() and suit == trump and higher == 0:
		var trump_left: Array = unknown.get(trump, [])
		var length := Game._in_suit(v.hand, trump).size()
		if length > 1:
			value += minf(2.0, trump_left.size() * 0.65) * progress
	if v.trick.is_empty() and suit != trump and higher == 0 and v.hand.size() > 2:
		var other_cards: Array = unknown.get(suit, [])
		value += minf(1.0, other_cards.size() * 0.28) # Cash before its suit gets shorter.
	if v.trick.is_empty() and suit != trump and trump != "" and higher > 0:
		var partner := (seat + 2) % 4
		if suit in v.voids[partner] and suit not in v.voids[(seat + 1) % 4] \
				and suit not in v.voids[(seat + 3) % 4]:
			var can_ruff := 1.0 - _void_chance(v, partner, trump, unknown.get(trump, []))
			value += 1.15 * can_ruff * progress
	return value


static func _higher_chance(v: Dictionary, seat: int, suit: String, rank: int, reverse: bool,
		unknown: Dictionary) -> float:
	var options := 0
	for card: String in unknown.get(suit, []):
		var other := Game.rank_of(card)
		if (other < rank if reverse else other > rank):
			var indicator: String = v.trump.get("card", "")
			if card == indicator:
				if seat == v.bidder:
					return 1.0
			else:
				options += 1
	return 1.0 - _miss_chance(v, seat, suit, options)


static func _miss_chance(v: Dictionary, seat: int, suit: String, cards: int) -> float:
	if suit in v.voids[seat]:
		return 1.0
	var slots := 0
	var seat_slots := 0
	for player in range(4):
		if player != v.seat and suit not in v.voids[player]:
			var size: int = v.hand_sizes[player] - int(v.indicator_outstanding and player == v.bidder)
			slots += size
			if player == seat:
				seat_slots = size
	# Deal the outstanding cards into eligible slots without replacement.
	var chance := 1.0
	for i in range(cards):
		if slots - i <= seat_slots:
			return 0.0 if seat_slots > 0 else 1.0
		chance *= float(slots - i - seat_slots) / (slots - i)
	return chance


static func _void_chance(v: Dictionary, seat: int, suit: String, cards: Array) -> float:
	var count := cards.size()
	if v.trump.get("card", "") in cards:
		if seat == v.bidder:
			return 0.0
		count -= 1
	return _miss_chance(v, seat, suit, count)


static func _counted_endgame(v: Dictionary, ranked: Array[Dictionary], deadline: int) -> Dictionary:
	var fallback: Dictionary = ranked[0].action
	if not v.trump.revealed or v.hand.size() > 3 or ranked.size() == 1:
		return fallback
	var hands := [[], [], [], []]
	hands[v.seat] = v.hand
	var counts: Array = v.hand_sizes.duplicate()
	counts[v.seat] = 0
	var seen := _seen(v)
	var outstanding: Array[Dictionary] = []
	for card: String in Game.deck():
		if seen.has(card):
			continue
		var holders: Array[int] = []
		for player in range(4):
			if counts[player] == 0:
				continue
			if card == v.trump.card:
				if player == v.bidder:
					holders.append(player)
			elif Game.suit_of(card) not in v.voids[player]:
				holders.append(player)
		outstanding.append({"card": card, "holders": holders, "count": holders.size()})
	if outstanding.size() > 6:
		return fallback
	outstanding.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.count < b.count)
	var allocations: Array[Array] = []
	_count_allocations(outstanding, 0, counts, hands, allocations)
	if allocations.is_empty() or allocations.size() > MAX_ENDGAME_DEALS:
		return fallback
	var totals: Array[float] = []
	totals.resize(ranked.size())
	totals.fill(0.0)
	for allocation: Array in allocations:
		var state := _play_state(v, allocation, v.trump.mode, v.trump.suit, v.trump.card)
		for i in range(ranked.size()):
			var value := _rollout(state, v, ranked[i].action, deadline)
			if value == INF:
				return fallback
			totals[i] += value
	var best := 0
	for i in range(1, totals.size()):
		if totals[i] > totals[best]:
			best = i
	return ranked[best].action


static func _count_allocations(cards: Array[Dictionary], index: int, counts: Array, hands: Array,
		allocations: Array[Array]) -> void:
	if allocations.size() > MAX_ENDGAME_DEALS:
		return
	if index == cards.size():
		if counts == [0, 0, 0, 0]:
			allocations.append(hands.duplicate(true))
		return
	var entry := cards[index]
	for player: int in entry.holders:
		if counts[player] > 0:
			counts[player] -= 1
			hands[player].append(entry.card)
			_count_allocations(cards, index + 1, counts, hands, allocations)
			hands[player].pop_back()
			counts[player] += 1


static func _search(v: Dictionary, ranked: Array[Dictionary], rng: RandomNumberGenerator,
		deadline: int, expert: bool) -> Dictionary:
	var width := 4 if expert else 2
	var sample_limit := MAX_SAMPLES if expert else 5
	var candidates: Array[Dictionary] = ranked.slice(0, width)
	for entry: Dictionary in ranked.slice(width):
		if entry.action.type == "ask":
			candidates.append(entry)
			break
	var totals: Array[float] = []
	totals.resize(candidates.size())
	totals.fill(0.0)
	var squared_gaps: Array[float] = []
	squared_gaps.resize(candidates.size() * candidates.size())
	squared_gaps.fill(0.0)
	var played: Array = [[], [], [], []]
	for entry: Dictionary in v.history:
		for play: Dictionary in entry.cards:
			played[play.seat].append(play.card)
	for play: Dictionary in v.trick:
		played[play.seat].append(play.card)
	var available := Game.deck()
	for card: String in _seen(v):
		available.erase(card)
	var forced: bool = not v.auction.is_empty() and v.auction.back().get("forced", false)
	var samples := 0
	var attempts := 0
	while samples < sample_limit and attempts < sample_limit * 4 and Time.get_ticks_usec() < deadline:
		attempts += 1
		var state := _sample(v, rng, available.duplicate(), played, forced)
		if state.is_empty():
			continue
		var outcomes: Array[float] = []
		for entry: Dictionary in candidates:
			var value := _rollout(state, v, entry.action, deadline, expert and samples % 3 != 0)
			if value == INF:
				break
			outcomes.append(value)
		if outcomes.size() != candidates.size():
			break
		for i in range(candidates.size()):
			totals[i] += outcomes[i]
			if expert:
				for j in range(i):
					var gap := outcomes[i] - outcomes[j]
					squared_gaps[i * candidates.size() + j] += gap * gap
		samples += 1
		if samples >= MIN_SAMPLES and samples % 4 == 0:
			if _clear_leader(totals, squared_gaps, samples) or (samples >= 20 and squared_gaps.max() == 0):
				break
	if samples < (1 if expert else 3):
		return ranked[0].action
	var best: Dictionary = ranked[0].action
	var best_value := -INF
	for i in range(candidates.size()):
		var value: float = totals[i] / samples + candidates[i].value * (0.14 if expert else 0.75)
		if value > best_value:
			best_value = value
			best = candidates[i].action
	return best


static func _clear_leader(totals: Array[float], squared_gaps: Array[float], samples: int) -> bool:
	# Differences on the same deal cancel most of the luck in the draw.
	var best := totals.find(totals.max())
	for i in range(totals.size()):
		if i == best:
			continue
		var gap := (totals[best] - totals[i]) / samples
		var squares := squared_gaps[maxi(best, i) * totals.size() + mini(best, i)]
		var error := sqrt(maxf(0.0, squares / samples - gap * gap) / (samples - 1))
		if gap <= 1.8 * error:
			return false
	return true


static func _shuffle(cards: Array, rng: RandomNumberGenerator) -> void:
	for i in range(cards.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var card: Variant = cards[j]
		cards[j] = cards[i]
		cards[i] = card


static func _sample(v: Dictionary, rng: RandomNumberGenerator, available: Array,
		played: Array, forced: bool) -> Dictionary:
	var hands: Array = [[], [], [], []]
	var seat: int = v.seat
	var bidder: int = v.bidder
	hands[seat] = v.hand.duplicate()
	var capacity: Array = v.hand_sizes.duplicate()
	capacity[seat] = 0
	var mode: String = v.trump.get("mode", "")
	var trump: String = v.trump.get("suit", "")
	var indicator: String = v.trump.get("card", "")
	if mode == "" and v.rules.seventh and not available.is_empty() and rng.randf() < 0.04:
		mode = "seventh"
		indicator = available[rng.randi_range(0, available.size() - 1)]
		trump = Game.suit_of(indicator)
	if mode == "seventh" and bidder != seat and indicator in available:
		capacity[bidder] -= 1
		available.erase(indicator)
		if v.trump.revealed:
			hands[bidder].append(indicator)

	# Place the cards with fewest possible holders first. Failed assignments are resampled.
	var cards: Array[Dictionary] = []
	_shuffle(available, rng)
	for card: String in available:
		var eligible: Array[int] = []
		var suit := Game.suit_of(card)
		for player in range(4):
			if capacity[player] > 0 and suit not in v.voids[player]:
				eligible.append(player)
		if eligible.is_empty():
			return {}
		cards.append({"card": card, "holders": eligible, "count": eligible.size()})
	cards.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.count < b.count)
	for entry: Dictionary in cards:
		var weights: Array[float] = []
		var total := 0.0
		var honors := 1.0 if Game.rank_of(entry.card) >= 6 else 0.0
		for player: int in entry.holders:
			var weight: float = capacity[player]
			# Bids are noisy evidence. A dealer forced to 16 showed no strength.
			if v.bids[player] > 0 and not (forced and player == bidder):
				weight *= 1.0 + honors * (0.25 + 0.12 * (v.bids[player] - 16))
			weights.append(weight)
			total += weight
		if total == 0.0:
			return {}
		var pick := rng.randf() * total
		for i in range(weights.size()):
			pick -= weights[i]
			if pick < 0.0 or i == weights.size() - 1 and weights[i] > 0.0:
				var holder: int = entry.holders[i]
				capacity[holder] -= 1
				hands[holder].append(entry.card)
				break
	if capacity != [0, 0, 0, 0]:
		return {}

	var full: Array = []
	for player in range(4):
		var original: Array = hands[player] + played[player]
		if mode == "seventh" and not v.trump.revealed and player == bidder:
			original.append(indicator)
		if original.size() != 8 or Game.deal_rejection(original) != "":
			return {}
		full.append(original)
	if mode == "":
		var first: Array = []
		# A winning bid is evidence that the first packet had playable strength.
		for i in range(3 if not forced else 1):
			var packet: Array = full[bidder].duplicate()
			_shuffle(packet, rng)
			packet.resize(4)
			first = packet
			if _hand_power(first) >= (v.bid - 13.5) / 0.65:
				break
		var trump_actions: Array[Dictionary] = []
		for suit: String in Game.SUITS:
			var opposing: Array = full[(bidder + 1) % 4] + full[(bidder + 3) % 4]
			if not Game._in_suit(full[bidder] + full[(bidder + 2) % 4], suit).is_empty() \
					and not Game._in_suit(opposing, suit).is_empty():
				trump_actions.append({"type": "trump", "mode": "suit", "suit": suit})
		for option: String in ["joker", "reverse"]:
			if v.rules[option]:
				trump_actions.append({"type": "trump", "mode": option})
		if trump_actions.is_empty():
			return {}
		var choice := _pick_trump({"hand": first}, trump_actions, 2)
		mode = choice.mode
		trump = choice.get("suit", "")
		match mode:
			"suit": indicator = "2" + trump
			"reverse": indicator = "2s"
			"joker": indicator = "joker"
	if trump != "":
		for side in range(2):
			if Game._in_suit(full[side] + full[side + 2], trump).is_empty():
				return {}
	return _play_state(v, hands, mode, trump, indicator)


static func _play_state(v: Dictionary, hands: Array, mode: String, trump: String,
		indicator: String) -> Dictionary:
	return {
		"rules": v.rules, "phase": "play", "dealer": v.dealer, "actor": v.seat,
		"score": v.score, "hands": hands, "bids": v.bids, "bidder": v.bidder,
		"bid": v.bid, "target": v.target, "mode": mode, "trump_suit": trump, "indicator": indicator,
		"revealed": v.trump.revealed, "asked_by": v.asked_by, "stake": v.stake, "solo": v.solo,
		"trick": v.trick, "history": v.history, "points": v.points, "wins": v.wins,
		"wins_after_reveal": v.wins_after_reveal, "paired": v.paired, "voids": v.voids,
		"reveal_at": v.reveal_at,
	}


static func _rollout(state: Dictionary, v: Dictionary, action: Dictionary, deadline: int,
		tactical: bool = false) -> float:
	var game := Game.from_dict(state)
	if game.act(v.seat, action).is_empty():
		return INF
	var seen: Array[String] = []
	for entry: Dictionary in game.history:
		for play: Dictionary in entry.cards:
			seen.append(play.card)
	for play: Dictionary in game.trick:
		seen.append(play.card)
	while game.turn() >= 0:
		if Time.get_ticks_usec() >= deadline:
			return INF
		var seat := game.turn()
		var actions := game.legal(seat)
		var move: Dictionary = actions[0]
		if actions.size() > 1:
			if tactical and game.revealed and game.solo < 0:
				move = _sampled_play(game, actions, seen)
			else:
				var trump := {"revealed": game.revealed}
				if game.revealed or seat == game.bidder:
					trump["mode"] = game.mode
					trump["suit"] = game.trump_suit
				move = _medium({
					"seat": seat, "hand": game.hands[seat], "trump": trump,
					"trick": game.trick, "seen": seen, "solo": game.solo,
				}, actions)
		game.act(seat, move)
		if move.type == "play":
			seen.append(move.card)
	var side: int = v.seat % 2
	var contract: int = (v.solo if v.solo >= 0 else v.bidder) % 2
	var sign := 1.0 if side == contract else -1.0
	var gain: int = game.score[contract] - v.score[contract]
	if game.winner >= 0:
		return 17.0 if game.winner == side else -17.0
	if gain == 0:
		return 0.0
	var margin: int = game.wins[contract] - 8 if v.solo >= 0 else game.points[contract] - game.target
	return sign * (gain * 3.2 + clampf(margin, -10.0, 10.0) * 0.30)


# Within a sampled deal, account for the cards that can still overtake this
# trick. Mix this policy with the public-information rollout to cover both
# careful opponents and opponents who misjudge whether a trick is safe.
static func _sampled_play(game: Game, actions: Array, seen: Array[String]) -> Dictionary:
	var best: Dictionary = actions[0]
	var best_value := -INF
	var seat := game.turn()
	var trump := game.trump_suit
	var reverse := game.mode == "reverse"
	var pot := _trick_pips(game.trick)
	var left := 3 - game.trick.size()
	var hand: Array = game.hands[seat]
	var led := "" if game.trick.is_empty() else Game.suit_of(game.trick[0].card)
	var winning_side := -1
	var winning_strength := -1
	for play: Dictionary in game.trick:
		var strength := _trick_strength(play.card, led, trump, reverse)
		if strength > winning_strength:
			winning_side = play.seat % 2
			winning_strength = strength
	var threats := {}
	for action: Dictionary in actions:
		if action.type == "marriage":
			return action
		var card: String = action.card
		var suit := Game.suit_of(card)
		var lead_suit := suit if led == "" else led
		if not threats.has(lead_suit):
			var strongest := [-1, -1]
			for offset in range(1, left + 1):
				var player := (seat + offset) % 4
				var follow := -1
				var ruff := -1
				for other: String in game.hands[player]:
					var other_suit := Game.suit_of(other)
					if other_suit == lead_suit:
						follow = maxi(follow, _trick_strength(other, lead_suit, trump, reverse))
					elif other_suit == trump:
						ruff = maxi(ruff, _trick_strength(other, lead_suit, trump, reverse))
				strongest[player % 2] = maxi(strongest[player % 2], follow if follow >= 0 else ruff)
			threats[lead_suit] = strongest
		var strength := _trick_strength(card, lead_suit, trump, reverse)
		var side := seat % 2
		var ours: int = threats[lead_suit][side]
		var theirs: int = threats[lead_suit][1 - side]
		if winning_side == side:
			ours = maxi(ours, winning_strength)
		if winning_side == 1 - side:
			theirs = maxi(theirs, winning_strength)
		var capture := float(maxi(ours, strength) > theirs)
		var pips := Game.card_points(card)
		var rank := Game.rank_of(card)
		var top := 7 - rank if reverse else rank
		var higher := 0
		for r in range(top + 1, 8):
			var other: String = Game.RANKS[7 - r if reverse else r] + suit
			higher += int(other not in hand and other not in seen)
		var cost := 0.16 * top + 0.85 / (1.0 + higher)
		if suit == trump:
			cost += 0.65
		var value := capture * (1.4 * (pot + pips) + left * 0.65 + 1.15) - pips - cost
		if value > best_value:
			best = action
			best_value = value
	return best
