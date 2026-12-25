extends SceneTree

const Game = preload("res://core/game.gd")
const AI = preload("res://core/ai.gd")
const RANKS := ["7", "8", "Q", "K", "10", "A", "9", "J"]
const PIPS := [0, 0, 0, 0, 1, 1, 2, 3]

var failed := false
var expert_moves := 0
var expert_usec := 0
var expert_max := 0
var coverage := {}
var context := ""
var ladder_only := false
var first_seed := 58_329
var contracts := {}
var trump_results := {}
var redeals := {}
var stakes := {}
var made := 0
var scored := 0


func _initialize() -> void:
	var matches := 20
	var args := OS.get_cmdline_user_args()
	while not args.is_empty():
		var option: String = args[0]
		args.remove_at(0)
		if option == "--ladder-only":
			ladder_only = true
		elif option in ["--matches", "--seed"] and not args.is_empty() and args[0].is_valid_int():
			var value := int(args[0])
			if option == "--seed":
				first_seed = value
			elif value > 0:
				matches = value
			else:
				_usage()
				return
			args.remove_at(0)
		else:
			_usage()
			return
	if not ladder_only:
		_rule_cases()
	var names := ["Easy", "Medium", "Hard", "Expert"]
	print("First seed %d, stride 55103, two matches per seed" % first_seed)
	for high in range(1, 4):
		contracts.clear()
		trump_results.clear()
		redeals.clear()
		stakes.clear()
		made = 0
		scored = 0
		var wins := 0
		for i in range(matches):
			if failed:
				quit(1)
				return
			wins += int(_match(high, i))
		print("%s vs %s: %d / %d (%.1f%%)" % [
			names[high], names[high - 1], wins, matches, 100.0 * wins / matches,
		])
		for level in [high - 1, high]:
			print("  %s contracts: %s" % [names[level], _bid_report(contracts.get(level, {}))])
			print("  %s by trump: %s" % [names[level], _bid_report(trump_results.get(level, {}))])
			print("  %s by stake: %s" % [names[level], _bid_report(stakes.get(level, {}))])
		print("  Table: %d / %d made (%.1f%%), redeals %s" % [
			made, scored, 100.0 * made / maxi(1, scored), redeals,
		])
	print("Expert: %.3f ms/move mean, %.3f ms max (%d decisions)" % [
		expert_usec / (1000.0 * maxi(1, expert_moves)), expert_max / 1000.0, expert_moves,
	])
	if not ladder_only:
		print("Coverage: ", coverage)
	quit(1 if failed else 0)


func _usage() -> void:
	printerr("Usage: godot --headless --path . -s tools/sim.gd -- [--ladder-only] [--matches N] [--seed N]")
	quit(2)


func _bid_report(bids: Dictionary) -> String:
	var total := 0
	for counts: Array in bids.values():
		total += counts[0]
	var values := bids.keys()
	values.sort()
	var report: PackedStringArray = []
	for value: Variant in values:
		var counts: Array = bids[value]
		report.append("%s: %d (%.1f%%), made %d/%d (%.1f%%)" % [
			value, counts[0], 100.0 * counts[0] / total,
			counts[1], counts[2], 100.0 * counts[1] / maxi(1, counts[2]),
		])
	return "; ".join(report)


func _record_contract(level: int, event: Dictionary, mode: String, stake: int) -> void:
	scored += 1
	made += int(event.made)
	var bid_counts := _contract_counts(contracts, level, event.bid)
	bid_counts[1] += int(event.made)
	bid_counts[2] += 1
	for group: Array in [[trump_results, mode], [stakes, stake]]:
		var counts := _contract_counts(group[0], level, group[1])
		counts[0] += 1
		counts[1] += int(event.made)
		counts[2] += 1


func _contract_counts(table: Dictionary, level: int, key: Variant) -> Array:
	if not table.has(level):
		table[level] = {}
	if not table[level].has(key):
		table[level][key] = [0, 0, 0]
	return table[level][key]


func _check(condition: bool, message: String) -> void:
	if not condition and not failed:
		failed = true
		printerr("Simulation failed (%s): %s" % [context, message])


func _hit(key: String) -> void:
	coverage[key] = coverage.get(key, 0) + 1


func _match(high: int, index: int) -> bool:
	var settings := Game.default_rules() if ladder_only else _settings(index / 2)
	var seed := first_seed + (index / 2) * 55_103
	var stronger := index % 2
	var rng := RandomNumberGenerator.new()
	rng.seed = seed + 22_175
	var game := Game.new()
	var events := game.start_match(settings, seed)
	var saved: Game = null
	var audit := _new_audit()
	var hands := 1
	if not ladder_only:
		_observe(audit, events, settings)
	while game.winner < 0 and not failed:
		context = "%d vs %d, match %d, hand %d, %s" % [high, high - 1, index + 1, hands, game.phase]
		if game.turn() < 0:
			events = game.next_hand()
			if saved != null:
				_check(events == saved.next_hand(), "restored RNG produced a different next deal")
				saved = null
			audit = _new_audit()
			if not ladder_only:
				_observe(audit, events, settings)
			hands += 1
			_check(hands <= 256, "match did not terminate in 256 hands")
			continue
		var seat := game.turn()
		var level := high if seat % 2 == stronger else high - 1
		var actions := game.legal(seat)
		_check(not actions.is_empty(), "turn had no legal action")
		if failed:
			break
		if not ladder_only:
			_check(game.legal((seat + 1) % 4).is_empty(), "a seat can act out of turn")
			_views(game, audit)
		if not ladder_only and saved == null and game.history.size() == 1 and game.trick.is_empty():
			var state := game.to_dict()
			saved = Game.from_dict(JSON.parse_string(JSON.stringify(state)))
			_check(saved.view(seat) == game.view(seat), "JSON save changed the seat's view")
			_check(saved.legal(seat) == actions, "JSON save changed legal actions")
			_check(game.act(seat, {"type": "play", "card": "invalid"}).is_empty(),
				"accepted an illegal action")
			_check(game.to_dict() == state, "an illegal action changed the game")
			_counterfactual_views(game)
			_hit("json_restore")
		var public_view := game.view(seat)
		var start := Time.get_ticks_usec()
		var move := AI.choose(public_view, actions, level, rng)
		if level == 3:
			var elapsed := Time.get_ticks_usec() - start
			expert_moves += 1
			expert_usec += elapsed
			expert_max = maxi(expert_max, elapsed)
		_check(move in actions, "AI chose an illegal action")
		events = game.act(seat, move)
		_check(not events.is_empty(), "engine rejected a legal action")
		if saved != null:
			_check(events == saved.act(seat, move), "restored hand emitted different events")
			_check(game.to_dict() == saved.to_dict(), "restored hand diverged after the same action")
		for event: Dictionary in events:
			if event.type == "bid_won":
				var contract_level := high if event.seat % 2 == stronger else high - 1
				_contract_counts(contracts, contract_level, event.value)[0] += 1
			elif event.type == "hand_end" and game.solo < 0:
				var contract_level := high if event.scorer == stronger else high - 1
				_record_contract(contract_level, event, game.mode, game.stake)
			elif event.type == "redeal":
				redeals[event.reason] = redeals.get(event.reason, 0) + 1
		if not ladder_only:
			_observe(audit, events, settings)
	return game.winner == stronger


func _settings(pair: int) -> Dictionary:
	var rules := Game.default_rules()
	if pair % 5 == 0:
		return rules
	# Rotate through individual and combined changes while keeping mirrored matches identical.
	var keys := rules.keys()
	var mask := (pair * 213) % 1024
	for i in range(keys.size()):
		if mask & (1 << i):
			rules[keys[i]] = not rules[keys[i]]
	return rules


func _new_audit() -> Dictionary:
	return {
		"dealt": {}, "played": {}, "trick": [], "tricks": 0, "points": [0, 0],
		"revealed": false, "mode": "", "suit": "", "solo": -1, "dealer": -1,
		"deal_counts": [0, 0], "bidder": -1, "seventh": "",
	}


func _observe(audit: Dictionary, events: Array, settings: Dictionary) -> void:
	for event: Dictionary in events:
		match event.type:
			"hand_start":
				audit.dealer = event.dealer
			"deal":
				var round_index: int = event.round - 1
				var offset: int = audit.deal_counts[round_index] + 1
				_check(event.seat == (audit.dealer + offset) % 4, "deal is out of order")
				_check(event.cards.size() == 4, "deal packet does not contain four cards")
				audit.deal_counts[round_index] += 1
				if event.round == 2 and event.seat == audit.bidder:
					audit.seventh = event.cards[2]
				for card: String in event.cards:
					_check(card in Game.deck() and not audit.dealt.has(card), "invalid or repeated dealt card")
					audit.dealt[card] = event.seat
				if audit.dealt.size() == 32:
					_hit("full_deal")
			"bid_won":
				audit.bidder = event.seat
			"double", "redouble", "marriage", "ask":
				_hit(event.type)
			"single":
				audit.solo = event.seat
				_hit("single")
			"reveal":
				audit.revealed = true
				audit.mode = event.mode
				audit.suit = event.suit
				_hit("reveal_" + event.mode)
				if event.mode == "seventh":
					_check(event.card == audit.seventh, "reveal did not show the bidder’s seventh dealt card")
			"play":
				_check(audit.dealt.size() == 32, "play began before a 32-card deal")
				_check(audit.dealt.get(event.card, -1) == event.seat, "seat played another player's card")
				_check(not audit.played.has(event.card), "card played twice")
				audit.played[event.card] = true
				if not audit.trick.is_empty():
					var next: int = (audit.trick.back().seat + 1) % 4
					if audit.solo >= 0 and next == (audit.solo + 2) % 4:
						next = (next + 1) % 4
					_check(next == event.seat, "trick is out of seat order")
				elif audit.tricks == 0:
					var lead: int = audit.solo if audit.solo >= 0 else (audit.dealer + 1) % 4
					_check(lead == event.seat, "wrong first lead")
				else:
					_check(audit.last_winner == event.seat, "previous winner did not lead")
				audit.trick.append({"seat": event.seat, "card": event.card})
			"trick_won":
				var expected_size := 4 if audit.solo < 0 else 3
				_check(audit.trick.size() == expected_size and audit.trick == event.cards, "wrong trick cards")
				audit.tricks += 1
				var value := int(audit.tricks == 8 and settings.last_trick)
				var best := -1
				var winner_seat := -1
				var led: String = audit.trick[0].card.right(1)
				for play: Dictionary in audit.trick:
					var rank := RANKS.find(play.card.left(-1))
					value += PIPS[rank]
					var suit: String = play.card.right(1)
					if suit == led or suit == audit.suit:
						var strength := 7 - rank if audit.mode == "reverse" else rank
						strength += 8 if suit == audit.suit else 0
						if strength > best:
							best = strength
							winner_seat = play.seat
				_check(event.points == value and event.seat == winner_seat, "wrong trick winner or points")
				audit.points[event.seat % 2] += value
				audit.last_winner = event.seat
				audit.trick = []
				if audit.tricks == 8:
					var total: int = audit.points[0] + audit.points[1]
					if audit.solo >= 0:
						for card: String in audit.dealt:
							if audit.dealt[card] == (audit.solo + 2) % 4:
								total += PIPS[RANKS.find(card.left(-1))]
					_check(total == (29 if settings.last_trick else 28), "full hand points did not add up")
					_check(audit.played.size() == expected_size * 8, "wrong number of unique played cards")
			"hand_end":
				_check(audit.tricks == 8 and audit.points == event.points, "hand result points are incorrect")
				_check(audit.solo >= 0 or audit.revealed, "an unrevealed hand scored")
				_hit("scored_hand")
			"redeal":
				_hit("redeal_" + event.reason)


func _views(game: Game, audit: Dictionary) -> void:
	for seat in range(4):
		var v := game.view(seat)
		_check(v.hand == game.hands[seat], "view contains cards outside its seat's playable hand")
		_check(v.hand_sizes.size() == 4, "view reports the wrong number of hand sizes")
		if not game.revealed and seat != game.bidder and game.solo < 0:
			_check(v.trump == {"revealed": false}, "view disclosed a hidden trump mode, suit, or card")
		if not game.revealed and game.mode == "seventh" and game.indicator != "":
			_check(game.indicator not in v.hand, "seventh was playable before reveal")
			_check({"type": "play", "card": game.indicator} not in game.legal(seat),
				"unrevealed seventh was legal")
		var allowed: Array = v.hand + audit.played.keys()
		if v.trump.has("card"):
			allowed.append(v.trump.card)
		_check(_only_cards(v, allowed), "view leaked a card outside its hand or the public play")


func _only_cards(value: Variant, allowed: Array) -> bool:
	if value is Dictionary:
		for item: Variant in value.values():
			if not _only_cards(item, allowed):
				return false
	elif value is Array:
		for item: Variant in value:
			if not _only_cards(item, allowed):
				return false
	elif value is String and value.length() in [2, 3]:
		if value.right(1) in Game.SUITS and value.left(-1) in RANKS:
			return value in allowed
	return true


func _counterfactual_views(game: Game) -> void:
	for seat in range(4):
		var altered := Game.from_dict(game.to_dict())
		var before := game.view(seat)
		var left := (seat + 1) % 4
		var right := (seat + 3) % 4
		if not altered.hands[left].is_empty() and not altered.hands[right].is_empty():
			var card: String = altered.hands[left][0]
			altered.hands[left][0] = altered.hands[right][0]
			altered.hands[right][0] = card
		if not game.revealed and game.solo < 0 and seat != game.bidder:
			altered.trump_suit = "c" if game.trump_suit != "c" else "s"
			altered.indicator = "J" + altered.trump_suit
		_check(altered.view(seat) == before, "changing hidden information changed another seat's view")


func _rule_cases() -> void:
	context = "directed rule cases"
	var game := Game.new()
	game.start_match({"last_trick": true, "double": true}, 17)
	_check(game.turn() == 1, "auction did not start at dealer's right")
	_check({"type": "bid", "value": 29} in game.legal(1), "last-trick rule did not allow 29")
	game.act(1, {"type": "bid", "value": 16})
	game.act(2, {"type": "bid", "value": 17})
	game.act(3, {"type": "pass"})
	game.act(0, {"type": "pass"})
	_check({"type": "bid", "value": 17} in game.legal(1), "earlier bidder could not match")
	game.rules.match_bid = false
	_check({"type": "bid", "value": 17} not in game.legal(1), "matching stayed legal with the switch off")
	game.rules.match_bid = true
	game.act(1, {"type": "bid", "value": 17})
	_check({"type": "bid", "value": 17} not in game.legal(2), "later bidder could match back")
	game.act(2, {"type": "pass"})
	game.act(1, {"type": "trump", "mode": "seventh"})
	_check(game.turn() == 2, "wrong first defender asked to double")
	game.act(2, {"type": "skip"})
	game.act(0, {"type": "double"})
	_check(game.turn() == 1 and game.stake == 2, "double phase skipped the bidder")
	var second_deal := game.act(1, {"type": "redouble"})
	_check(game.stake == 4, "redouble did not set a four-point stake")
	for event: Dictionary in second_deal:
		if event.type == "deal" and event.seat == 1:
			_check(game.indicator == event.cards[2] and game.indicator not in game.hands[1],
				"bidder's seventh card is not held aside correctly")
			_hit("seventh_packet")
	for forced in [false, true]:
		game.start_match({"forced_dealer": forced, "match_bid": false}, 99)
		for seat in [1, 2, 3, 0]:
			game.act(seat, {"type": "pass"})
		_check(game.phase == ("trump" if forced else "between"), "all-pass setting was ignored")
		if forced:
			_check(game.bidder == 0 and game.bid == 16, "forced dealer did not take 16")
		else:
			_check(game.next_hand()[0].dealer == 1, "redeal did not advance counter-clockwise")

	var state := {
		"phase": "play", "actor": 2, "bidder": 2, "bid": 18, "target": 18, "mode": "seventh",
		"indicator": "Qd", "trump_suit": "d", "trick": [
			{"seat": 0, "card": "Js"}, {"seat": 1, "card": "Jd"},
		],
		"hands": [["9s"], ["Kd"], ["7c"], ["As"]], "rules": {"compulsory_ask": true, "last_trick": false},
	}
	game = Game.from_dict(state)
	_check(game.legal(2) == [{"type": "ask"}], "compulsory ask let a void player discard")
	var reveal := game.act(2, {"type": "ask"})
	_check(reveal[1].card == "Qd" and game.legal(2) == [{"type": "play", "card": "Qd"}],
		"bidder's own reveal did not require their seventh-card trump")
	var resumed := Game.from_dict(JSON.parse_string(JSON.stringify(game.to_dict())))
	_check(resumed.legal(2) == game.legal(2), "restoring immediately after ask lost the trump obligation")
	var trump_play := {"type": "play", "card": "Qd"}
	_check(game.act(2, trump_play) == resumed.act(2, trump_play), "restoring the reveal trick changed play")
	var trick_end := game.act(3, {"type": "play", "card": "As"})
	_check(trick_end[1].seat == 1, "a trump already played did not take effect on reveal")

	state.merge({
		"actor": 2, "mode": "reverse", "indicator": "2", "trump_suit": "",
		"trick": [{"seat": 0, "card": "Js"}, {"seat": 1, "card": "8s"}],
		"hands": [["9s"], ["Kd"], ["7c"], ["As"]],
	}, true)
	game = Game.from_dict(state)
	game.act(2, {"type": "ask"})
	game.act(2, {"type": "play", "card": "7c"})
	trick_end = game.act(3, {"type": "play", "card": "As"})
	_check(trick_end[1].seat == 1, "reverse ordering was not applied to the reveal trick")

	game = Game.from_dict({
		"phase": "play", "actor": 0, "bidder": 0, "mode": "suit", "trump_suit": "s",
		"revealed": true, "target": 18, "hands": [["Ks", "Qs"], ["7h"], [], []],
		"wins_after_reveal": [false, false],
	})
	_check({"type": "marriage"} not in game.legal(0), "marriage was offered before a qualifying trick")
	game.wins_after_reveal[0] = true
	var pair := game.act(0, {"type": "marriage"})
	_check(pair.size() == 1 and pair[0].target == 16, "bidder marriage missed the lower clamp")
	game.paired = false
	game.bidder = 1
	game.target = 26
	pair = game.act(0, {"type": "marriage"})
	_check(pair.size() == 1 and pair[0].target == 28, "defender marriage missed the upper clamp")

	game = Game.from_dict({
		"phase": "single", "actor": 1, "bidder": 0, "mode": "seventh", "indicator": "7d",
		"trump_suit": "d", "hands": [[], ["Js"], [], ["Jd"]],
	})
	var solo_events := game.act(1, {"type": "single"})
	_check(solo_events[0].type == "single" and game.turn() == 1 and game.stake == 3
		and game.hands[0] == ["7d"] and game.trump_suit == "", "single hand did not supersede trump")
	game.act(1, {"type": "play", "card": "Js"})
	_check(game.turn() == 2, "single-hand order after declarer is incorrect")

	state = {
		"phase": "play", "actor": 3, "bidder": 1, "bid": 29, "target": 29, "stake": 4,
		"mode": "joker", "indicator": "joker", "hands": [[], [], [], ["Jd"]],
		"trick": [{"seat": 0, "card": "Js"}, {"seat": 1, "card": "7d"}, {"seat": 2, "card": "9s"}],
		"rules": {"last_trick": true, "compulsory_ask": false, "under_half": true},
		"history": [{}, {}, {}, {}, {}, {}, {}], "points": [6, 14], "wins": [5, 2],
	}
	game = Game.from_dict(state)
	var annulled := game.act(3, {"type": "play", "card": "Jd"})
	_check(annulled[1].seat == 0 and annulled[2] == {"type": "redeal", "reason": "unrevealed"},
		"hidden trump affected play or an unrevealed hand scored")
	game = Game.from_dict(state)
	reveal = game.act(3, {"type": "ask"})
	_check(reveal[1].mode == "joker" and reveal[1].suit == "", "joker did not reveal as no trump")
	var scored := game.act(3, {"type": "play", "card": "Jd"})
	_check(scored[1].points == 9, "the last trick did not get its bonus")
	_check(scored[2].points == [15, 14] and scored[2].delta == -8
		and scored[3] == {"type": "match_end", "winner": 0}, "under-half penalty or match threshold was wrong")

	state.merge({
		"actor": 3, "solo": 3, "stake": 3, "mode": "single", "indicator": "",
		"trick": [{"seat": 2, "card": "7d"}, {"seat": 0, "card": "9d"}],
		"points": [0, 10], "wins": [0, 7],
	}, true)
	game = Game.from_dict(state)
	scored = game.act(3, {"type": "play", "card": "Jd"})
	_check(scored[2].made and scored[2].delta == 3, "single sweep did not score three points")
	state.wins = [1, 6]
	game = Game.from_dict(state)
	scored = game.act(3, {"type": "play", "card": "Jd"})
	_check(not scored[2].made and scored[2].delta == -3, "failed single sweep was not a three-point loss")
