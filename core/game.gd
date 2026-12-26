class_name TwentyNine
extends RefCounted

const SUITS := ["s", "h", "d", "c"]
const RANKS := ["7", "8", "Q", "K", "10", "A", "9", "J"]
const PIPS := [0, 0, 0, 0, 1, 1, 2, 3]
const DEFAULT_SINGLE_POINTS := 6
const LEGACY_SINGLE_POINTS := 3
const SAVE_FIELDS := [
	"rules", "phase", "dealer", "actor", "score", "winner", "hands", "stock",
	"passed", "bids", "bidder", "bid", "target", "mode", "trump_suit", "indicator",
	"revealed", "asked_by", "stake", "skips", "solo", "trick", "history", "points",
	"wins", "wins_after_reveal", "paired", "voids", "auction", "reveal_at",
]

var rules: Dictionary = _match_rules({}, DEFAULT_SINGLE_POINTS)
var phase: String = "idle"
var dealer: int = -1
var actor: int = -1
var score: Array = [0, 0]
var winner: int = -1
var hands: Array = [[], [], [], []]
var stock: Array = []
var passed: Array = []
var bids: Array = [0, 0, 0, 0]
var bidder: int = -1
var bid: int = 0
var target: int = 0
var mode: String = ""
var trump_suit: String = ""
var indicator: String = ""
var revealed: bool = false
var asked_by: int = -1
var stake: int = 1
var skips: int = 0
var solo: int = -1
var trick: Array = []
var history: Array = []
var points: Array = [0, 0]
var wins: Array = [0, 0]
var wins_after_reveal: Array = [false, false]
var paired: bool = false
var voids: Array = [[], [], [], []]
var auction: Array = []
var reveal_at: int = -1
var _rng := RandomNumberGenerator.new()


static func default_rules() -> Dictionary:
	# These switches also define the online lobby's boolean settings schema.
	return {
		"last_trick": false, "match_bid": true, "forced_dealer": false,
		"double": true, "seventh": true, "joker": false, "reverse": false,
		"single_hand": false, "under_half": false, "compulsory_ask": false,
	}


static func _match_rules(settings: Dictionary, single_default: int) -> Dictionary:
	var result := default_rules()
	for key: String in result:
		if settings.has(key):
			result[key] = bool(settings[key])
	var points_setting: Variant = settings.get("single_points")
	result["single_points"] = single_default
	if points_setting is int or points_setting is float:
		if points_setting == LEGACY_SINGLE_POINTS or points_setting == DEFAULT_SINGLE_POINTS:
			result["single_points"] = int(points_setting)
	return result


static func deck() -> Array[String]:
	var cards: Array[String] = []
	for suit: String in SUITS:
		for rank: String in RANKS:
			cards.append(rank + suit)
	return cards


static func suit_of(card: String) -> String:
	return card.right(1)


static func rank_of(card: String) -> int:
	return RANKS.find(card.left(-1))


static func card_points(card: String) -> int:
	return PIPS[rank_of(card)]


static func trick_winner(plays: Array, trump: String, reverse: bool) -> int:
	var led := suit_of(plays[0].card)
	var best_seat: int = plays[0].seat
	var best_value := -1
	for play: Dictionary in plays:
		var suit := suit_of(play.card)
		if suit != led and suit != trump:
			continue
		var rank := rank_of(play.card)
		if reverse:
			rank = 7 - rank
		var value := rank + (8 if suit == trump else 0)
		if value > best_value:
			best_value = value
			best_seat = play.seat
	return best_seat


func start_match(settings: Dictionary, rng_seed: int) -> Array[Dictionary]:
	rules = _match_rules(settings, DEFAULT_SINGLE_POINTS)
	_rng.seed = rng_seed
	dealer = -1
	score = [0, 0]
	winner = -1
	phase = "between"
	return next_hand()


func next_hand() -> Array[Dictionary]:
	if phase != "between":
		return []
	dealer = (dealer + 1) % 4
	phase = "auction"
	hands = [[], [], [], []]
	stock = deck()
	for i in range(stock.size() - 1, 0, -1):
		var j := _rng.randi_range(0, i)
		var card: String = stock[i]
		stock[i] = stock[j]
		stock[j] = card
	passed = []
	bids = [0, 0, 0, 0]
	bidder = -1
	bid = 0
	target = 0
	mode = ""
	trump_suit = ""
	indicator = ""
	revealed = false
	asked_by = -1
	stake = 1
	skips = 0
	solo = -1
	trick = []
	history = []
	points = [0, 0]
	wins = [0, 0]
	wins_after_reveal = [false, false]
	paired = false
	voids = [[], [], [], []]
	auction = []
	reveal_at = -1
	var events: Array[Dictionary] = [{"type": "hand_start", "dealer": dealer}]
	_deal(1, events)
	_set_turn((dealer + 1) % 4, events)
	return events


func turn() -> int:
	return actor


func legal(seat: int) -> Array[Dictionary]:
	var actions: Array[Dictionary] = []
	if actor < 0 or seat != actor:
		return actions
	match phase:
		"auction":
			actions.append({"type": "pass"})
			var minimum := 16 if bid == 0 else bid + 1
			if bid > 0 and rules.match_bid and _order(seat) < _order(bidder):
				minimum = bid
			for amount in range(minimum, 30 if rules.last_trick else 29):
				actions.append({"type": "bid", "value": amount})
		"trump":
			for suit: String in SUITS:
				actions.append({"type": "trump", "mode": "suit", "suit": suit})
			for option: String in ["seventh", "joker", "reverse"]:
				if rules[option]:
					actions.append({"type": "trump", "mode": option})
		"double", "redouble":
			actions.assign([{"type": "skip"}, {"type": phase}])
		"single":
			actions.assign([{"type": "skip"}, {"type": "single"}])
		"play":
			var hand: Array = hands[seat]
			var playable := hand
			if not trick.is_empty():
				var led := suit_of(trick[0].card)
				var followers := _in_suit(hand, led)
				if not followers.is_empty():
					playable = followers
				elif not revealed and solo < 0:
					actions.append({"type": "ask"})
					if rules.compulsory_ask or hand.is_empty():
						return actions
				elif asked_by == seat and trump_suit != "":
					var trumps := _in_suit(hand, trump_suit)
					if not trumps.is_empty():
						playable = trumps
			if _can_marry(seat):
				actions.append({"type": "marriage"})
			for card: String in playable:
				actions.append({"type": "play", "card": card})
	return actions


func act(seat: int, action: Dictionary) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	var allowed := false
	for option: Dictionary in legal(seat):
		if option == action:
			allowed = true
			break
	if not allowed:
		return events
	# A legacy save can be suspended after a defender has already won a trick.
	if _single_stopped():
		_finish_hand(events)
		return events
	match action.type:
		"bid", "pass":
			_auction_action(seat, action, events)
		"trump":
			_set_trump(seat, action, events)
		"double", "redouble", "skip":
			_offer_action(seat, action.type, events)
		"single":
			solo = seat
			stake = rules.single_points
			if mode == "seventh":
				hands[bidder].append(indicator)
			mode = "single"
			indicator = ""
			trump_suit = ""
			events.append({"type": "single", "seat": seat})
			_begin_play(events)
		"ask":
			_reveal(seat, events)
		"marriage":
			paired = true
			if seat % 2 == bidder % 2:
				target = maxi(16, target - 4)
			elif target < 28:
				target = mini(28, target + 4)
			events.append({"type": "marriage", "seat": seat, "target": target})
		"play":
			_play(seat, action.card, events)
	return events


func view(seat: int) -> Dictionary:
	var hand: Array = []
	var sizes: Array[int] = []
	var trump := {"revealed": revealed}
	for player in range(4):
		var size: int = hands[player].size()
		if mode == "seventh" and not revealed and player == bidder and indicator != "":
			size += 1
		sizes.append(size)
	if seat >= 0 and seat < 4:
		hand = hands[seat].duplicate()
	if revealed or (seat == bidder and bidder >= 0) or solo >= 0:
		trump.merge({"mode": mode, "suit": trump_suit, "card": indicator})
	return {
		"seat": seat, "phase": phase, "dealer": dealer, "turn": actor, "rules": rules.duplicate(),
		"hand": hand, "hand_sizes": sizes, "trump": trump, "bidder": bidder, "bid": bid,
		"bids": bids.duplicate(), "target": target, "auction": auction.duplicate(true),
		"stake": stake, "solo": solo, "trick": trick.duplicate(true), "history": history.duplicate(true),
		"points": points.duplicate(), "score": score.duplicate(), "winner": winner,
		"wins": wins.duplicate(), "wins_after_reveal": wins_after_reveal.duplicate(),
		"paired": paired, "asked_by": asked_by, "reveal_at": reveal_at, "voids": voids.duplicate(true),
	}


func to_dict() -> Dictionary:
	var state := {"version": 1, "rng_seed": str(_rng.seed), "rng_state": str(_rng.state)}
	for field: String in SAVE_FIELDS:
		var value: Variant = get(field)
		state[field] = value.duplicate(true) if value is Array or value is Dictionary else value
	return state


static func from_dict(state: Dictionary) -> TwentyNine:
	var game: TwentyNine = new()
	game.rules = _match_rules(state.get("rules", {}), LEGACY_SINGLE_POINTS)
	for field: String in SAVE_FIELDS:
		if field != "rules" and state.has(field):
			var value: Variant = state[field]
			game.set(field, _restore_value(value))
	if state.has("rng_seed"):
		game._rng.seed = int(state.rng_seed)
		game._rng.state = int(state.rng_state)
	return game


static func _restore_value(value: Variant) -> Variant:
	# JSON decodes every number as a float. This state contains only integer numbers.
	if value is float:
		return int(value)
	if value is Array:
		var array: Array = []
		for item: Variant in value:
			array.append(_restore_value(item))
		return array
	if value is Dictionary:
		var dictionary := {}
		for key: String in value:
			dictionary[key] = _restore_value(value[key])
		return dictionary
	return value


func _order(seat: int) -> int:
	return posmod(seat - dealer - 1, 4)


func _set_turn(seat: int, events: Array[Dictionary]) -> void:
	actor = seat
	events.append({"type": "turn", "seat": seat})


func _deal(round_number: int, events: Array[Dictionary]) -> void:
	for offset in range(1, 5):
		var seat := (dealer + offset) % 4
		var packet: Array[String] = []
		for i in range(4):
			var card: String = stock.pop_back()
			packet.append(card)
			if mode == "seventh" and round_number == 2 and seat == bidder and i == 2:
				indicator = card
				trump_suit = suit_of(card)
			else:
				hands[seat].append(card)
		events.append({"type": "deal", "seat": seat, "cards": packet, "round": round_number})


func _auction_action(seat: int, action: Dictionary, events: Array[Dictionary]) -> void:
	var event := {"type": action.type, "seat": seat}
	if action.type == "bid":
		bid = action.value
		bidder = seat
		bids[seat] = bid
		event["value"] = bid
	else:
		passed.append(seat)
	events.append(event)
	auction.append(event.duplicate())
	if passed.size() == 4:
		if not rules.forced_dealer:
			_redeal("all_pass", events)
			return
		bidder = dealer
		bid = 16
		bids[dealer] = bid
		var forced := {"type": "bid", "seat": dealer, "value": bid, "forced": true}
		auction.append(forced.duplicate())
		events.append(forced)
	if passed.size() >= 3 and bidder >= 0:
		target = bid
		phase = "trump"
		events.append({"type": "bid_won", "seat": bidder, "value": bid})
		_set_turn(bidder, events)
		return
	var next := (seat + 1) % 4
	while next in passed or next == bidder:
		next = (next + 1) % 4
	_set_turn(next, events)


func _set_trump(seat: int, action: Dictionary, events: Array[Dictionary]) -> void:
	mode = action.mode
	trump_suit = action.get("suit", "")
	match mode:
		"suit":
			indicator = "2" + trump_suit
		"joker":
			indicator = "joker"
		"reverse":
			indicator = "2s"
	events.append({"type": "trump_set", "seat": seat})
	if rules.double:
		phase = "double"
		skips = 0
		_set_turn((bidder + 1) % 4, events)
	else:
		_finish_deal(events)


func _offer_action(seat: int, option: String, events: Array[Dictionary]) -> void:
	match option:
		"double":
			stake = 2
			phase = "redouble"
			skips = 0
			events.append({"type": option, "seat": seat})
			_set_turn(bidder, events)
		"redouble":
			stake = 4
			events.append({"type": option, "seat": seat})
			_finish_deal(events)
		"skip":
			skips += 1
			if phase == "single":
				if skips == 4:
					_begin_play(events)
				else:
					_set_turn((seat + 1) % 4, events)
			elif skips == 2:
				_finish_deal(events)
			else:
				_set_turn((seat + 2) % 4, events)


func _finish_deal(events: Array[Dictionary]) -> void:
	_deal(2, events)
	for seat in range(4):
		var full: Array = hands[seat].duplicate()
		if mode == "seventh" and seat == bidder:
			full.append(indicator)
		var reason := deal_rejection(full)
		if not reason.is_empty():
			_redeal(reason, events)
			return
	if rules.single_hand:
		phase = "single"
		skips = 0
		_set_turn((dealer + 1) % 4, events)
	else:
		_begin_play(events)


static func deal_rejection(hand: Array) -> String:
	var pips := 0
	var jacks := 0
	for card: String in hand:
		var rank := rank_of(card)
		pips += PIPS[rank]
		jacks += int(rank == 7)
	if pips == 0:
		return "no_points"
	return "four_jacks" if jacks == 4 else ""


func _begin_play(events: Array[Dictionary]) -> void:
	if solo < 0 and trump_suit != "":
		var has_trump := [false, false]
		for seat in range(4):
			if not _in_suit(hands[seat], trump_suit).is_empty():
				has_trump[seat % 2] = true
		if mode == "seventh":
			has_trump[bidder % 2] = true
		if not has_trump[0] or not has_trump[1]:
			_redeal("no_trumps", events)
			return
	phase = "play"
	_set_turn(solo if solo >= 0 else (dealer + 1) % 4, events)


static func _in_suit(hand: Array, suit: String) -> Array[String]:
	var cards: Array[String] = []
	for card: String in hand:
		if suit_of(card) == suit:
			cards.append(card)
	return cards


func _can_marry(seat: int) -> bool:
	return revealed and trump_suit != "" and not paired and wins_after_reveal[seat % 2] \
		and "K" + trump_suit in hands[seat] and "Q" + trump_suit in hands[seat]


func _mark_void(seat: int, suit: String) -> void:
	if suit not in voids[seat]:
		voids[seat].append(suit)


func _reveal(seat: int, events: Array[Dictionary]) -> void:
	_mark_void(seat, suit_of(trick[0].card))
	asked_by = seat
	revealed = true
	reveal_at = history.size() * 4 + trick.size()
	events.append({"type": "ask", "seat": seat})
	events.append({
		"type": "reveal", "seat": bidder, "mode": mode, "suit": trump_suit, "card": indicator,
	})
	if mode == "seventh":
		hands[bidder].append(indicator)


func _play(seat: int, card: String, events: Array[Dictionary]) -> void:
	hands[seat].erase(card)
	if asked_by == seat and trump_suit != "" and suit_of(card) != trump_suit:
		_mark_void(seat, trump_suit)
	if not trick.is_empty() and suit_of(card) != suit_of(trick[0].card):
		_mark_void(seat, suit_of(trick[0].card))
	trick.append({"seat": seat, "card": card})
	events.append({"type": "play", "seat": seat, "card": card, "trick": history.size()})
	asked_by = -1
	if trick.size() < (4 if solo < 0 else 3):
		var next := (seat + 1) % 4
		if solo >= 0 and next == (solo + 2) % 4:
			next = (next + 1) % 4
		_set_turn(next, events)
		return
	var taker := trick_winner(trick, trump_suit if revealed else "", revealed and mode == "reverse")
	var value := 0
	for play: Dictionary in trick:
		value += card_points(play.card)
	if history.size() == 7 and rules.last_trick:
		value += 1
	var side := taker % 2
	points[side] += value
	wins[side] += 1
	if revealed:
		wins_after_reveal[side] = true
	var result := {"type": "trick_won", "seat": taker, "cards": trick, "points": value}
	history.append(result)
	events.append(result.duplicate(true))
	trick = []
	if history.size() == 8 or _single_stopped():
		_finish_hand(events)
	elif hands[taker].is_empty():
		# A bidder cannot lead the still-hidden seventh card.
		_redeal("unrevealed", events)
	else:
		_set_turn(taker, events)


func _single_stopped() -> bool:
	return solo >= 0 and wins[1 - solo % 2] > 0


func _finish_hand(events: Array[Dictionary]) -> void:
	if solo < 0 and not revealed:
		_redeal("unrevealed", events)
		return
	var side := (solo if solo >= 0 else bidder) % 2
	var made: bool = wins[side] == 8 if solo >= 0 else points[side] >= target
	var delta := stake if made else -stake
	if solo < 0 and not made and rules.under_half and 2 * points[side] < target:
		delta *= 2
	score[side] += delta
	actor = -1
	phase = "between"
	events.append({
		"type": "hand_end", "made": made, "bid": bid, "target": target, "scorer": side,
		"points": points.duplicate(), "delta": delta, "score": score.duplicate(),
	})
	if absi(score[side]) >= 6:
		winner = side if score[side] >= 6 else 1 - side
		phase = "match_over"
		events.append({"type": "match_end", "winner": winner})


func _redeal(reason: String, events: Array[Dictionary]) -> void:
	phase = "between"
	actor = -1
	events.append({"type": "redeal", "reason": reason})
