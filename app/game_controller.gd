class_name GameController
extends Node
## Runs the match: asks the core whose turn it is, lets AI seats think off the main thread,
## feeds the event stream to the table and HUD, and turns taps and buttons into actions.
## 1.1: the deal is gathered in rounds of four packets, a trick award is one block whose credit happens once (idempotent,
## keyed by the trick number), and the hand's points are always rebuilt from the credited tricks.

signal human_done

# B3: managed sessions persist each accepted event batch and own match navigation.
signal session_finished
var checkpoint: Callable
var animate_score := true
var _ai_task := -1

func _exit_tree() -> void:
	if _ai_task != -1:
		WorkerThreadPool.wait_for_task_completion(_ai_task)
# End B3

const SIDE_MARK := ["●", "◆"]
const REDEAL_REASONS := {
	"all_pass": "Everyone passed: new deal.",
	"no_points": "A hand with no point card: new deal.",
	"four_jacks": "One player holds all four jacks: new deal.",
	"no_trumps": "One side has no trump card: new deal.",
	"unrevealed": "The trump was never shown: new deal.",
}

var gt: GameTheme
var board: Board3D
var hud: Hud
var fx: Fx
var fx_back: Fx
var want := ""
var switch_cb: Callable
var core
var rng := RandomNumberGenerator.new()
var local_seat := 0                    # the seat that sits at the bottom (online play: the seat of this phone)
var level := 1
var autoplay := false
var shots_dir := ""
var seq_dir := ""                      # debug: frame sequences of the deal and of the trick awards
var seq_step := 100.0
var seq_done := {}
var shot_n := 0
var fast := false
var max_hands := 1000

# hand state, rebuilt from events
var dealer := 0
var bidder := -1
var solo_seat := -1
var high_bid := 0
var target := 0
var trump_suit := ""
var trump_known := false
var stage := "none"                    # none | first | bidding | hand
var points := [0, 0]                   # credited hand points per side
var trick_wins := [0, 0]               # credited tricks per side
var credited := {}                     # trick index -> {seat, points}: the single source of the hand totals
var tricks_done := 0                   # awards that finished: the "Trick n / 8" of the panel is tricks_done + 1
var trick_idx := 0                     # tricks completed in the event stream
var leader := 0
var lead_seat := -1                    # the seat that "Leads" until it plays
var trick: Array = []
var last_trick: Array = []
var last_info := {}
var mult := 1
var hand_no := 0
var score := [0, 0]
var ask_pending := -1
var awaiting_human := false
var hand_log: Array = []
var auction_log: Array = []            # the public turns of the auction, in order: {seat, kind: bid|pass, value, forced, matched}
var auction_actor := -1                # the seat whose turn it is in the auction (as presented)
var auction_award := {}                # {seat, value} for the moment the bid is awarded
var offer_actor := -1                  # the seat that decides the single-hand offer now (as presented)
var doubler := -1                      # who doubled this hand
var decision_seq := 0                  # a new number for every decision of the local player
var _pending_action := {}
var _continue := false
var finished := false
var log_events := false
var shot_kinds := {}
var stop_after_reveal := false
var _stop_armed := false

func setup(t: GameTheme, b: Board3D, h: Hud, f: Fx, fb: Fx) -> void:
	gt = t
	board = b
	hud = h
	fx = f
	fx_back = fb
	board.local_seat = local_seat
	board.reason_cb = Callable(self, "reason_for")
	board.play_requested.connect(_on_play_requested)
	board.illegal_tapped.connect(func(_id, why): hud.show_toast(why))
	board.background_tapped.connect(_on_bg_tap)
	board.sfx.connect(func(n): Audio.sfx(n))
	board.sfx_vol.connect(func(n, db): Audio.sfx(n, db))
	board.reveal_fx.connect(func(p, s, st):
		fx_back.table_top = board.backdrop.to_screen(Vector2(0.5, float(gt.data.get("table_far", 0.45)))).y
		fx_back.reveal(p, s, st, hud_lamp()))
	board.burst_fx.connect(func(p, k): fx.burst(p, k))
	hud.action_chosen.connect(_on_action_chosen)
	hud.continue_pressed.connect(func(): _continue = true)
	hud.peek_pressed.connect(_peek)
	hud.last_trick_pressed.connect(_show_last_trick)
	hud.speed_pressed.connect(cycle_speed)
	hud.theme_chosen.connect(func(id): if switch_cb.is_valid(): switch_cb.call(id))

func _show_last_trick() -> void:
	if last_trick.size() > 0:
		hud.show_last_trick(last_trick, last_info)
	else:
		hud.show_toast("No trick has been played yet.")

## After the player renamed a seat: plates, bids, history and the last-trick line use the new names.
func refresh_names() -> void:
	hud.refresh_names()
	if core != null:
		restore_last(core.history)

func refresh_after_switch() -> void:
	# the HUD replays its own remembered state; the names may differ in the new theme
	hud.refresh_names()
	_push_hand()
	hud.set_turn(hud.turn_seat)

func _trump_view() -> Dictionary:
	return core.view(local_seat).get("trump", {})

func _peek() -> void:
	var tv := _trump_view()
	var face := "marker_" + String(tv.get("suit", "")) if String(tv.get("mode", "")) == "suit" else "marker_" + String(tv.get("mode", ""))
	if String(tv.get("mode", "")) == "seventh":
		face = String(tv.get("card", ""))
	board.anim_peek(face)

func hud_lamp() -> Vector2:
	var l: Array = gt.data.get("lamps", [])
	if l.is_empty():
		return Vector2(board.view_size().x * 0.5, 120.0)
	return board.backdrop.to_screen(Vector2(l[0][0], l[0][1]))

func cycle_speed() -> void:
	var names := ["Calm", "Normal", "Fast"]
	var vals := [1.35, 1.0, 0.6]
	var i := vals.find(board.speed)
	i = (i + 1) % 3
	board.speed = vals[i]
	hud.set_speed_level(i)
	hud.show_toast("Speed: " + names[i], 1.0)

## A tap outside the controls finishes whatever is moving (the deal, an award) and cuts waits short. It never plays for the player.
func _on_bg_tap() -> void:
	if not awaiting_human or board.block_active():
		board.skip_all()
		fx_back.clear_reveals()      # a decoration of the reveal goes in the same frame

# --- the loop -------------------------------------------------------------------------------------

# B3: restore the authoritative state and pending result before taking another turn.
func run(seed_: int, rules: Dictionary, saved := {}, restore: Callable = Callable()) -> void:
	if not checkpoint.is_valid():
		Audio.play_music(gt.id)
	var ev: Array
	if saved.is_empty():
		core = CoreLoader.make_game()
		rng.seed = seed_
		ev = core.start_match(rules, seed_)
		await process(ev)
	else:
		core = TwentyNine.from_dict(saved.game)
		rng.seed = int(saved.ai.seed)
		rng.state = int(saved.ai.state)
		restore.call()
		for event: Dictionary in saved.ending:
			await _ev(event)
	while true:
		while get_tree().paused:
			await get_tree().process_frame
		var seat: int = core.turn()
		if seat == -1:
			if finished or hand_no >= max_hands:
				break
			ev = core.next_hand()
			await process(ev)
			continue
		if seat == local_seat:
			await human_turn()
		else:
			await ai_turn(seat)
	if checkpoint.is_valid():
		session_finished.emit()
	else:
		print("match finished, score ", score)
		get_tree().quit()
# End B3

func ai_turn(seat: int) -> void:
	var view: Dictionary = core.view(seat)
	var legal: Array = core.legal(seat)
	if legal.is_empty():
		push_error("no legal actions for seat %d" % seat)
		return
	var holder := {"action": {}}
	var lvl := level
	var seed_i := rng.randi()
	# B3: reap an in-flight job on leaving the table, and support threadless web exports.
	var choose := func():
		var r := RandomNumberGenerator.new()
		r.seed = seed_i
		holder["action"] = CoreLoader.ai_choose(view, legal, lvl, r)
	if OS.has_feature("web"):
		choose.call()
	else:
		_ai_task = WorkerThreadPool.add_task(choose)
	var think := rng.randf_range(0.55, 1.0) if legal[0]["type"] != "play" else rng.randf_range(0.4, 0.8)
	if fast:
		think = 0.02
	var t0 := Time.get_ticks_msec()
	var gen := board.skip_gen
	while get_tree().paused or (_ai_task != -1 and not WorkerThreadPool.is_task_completed(_ai_task)) or ((Time.get_ticks_msec() - t0) < think * 1000.0 and gen == board.skip_gen):
		await get_tree().process_frame
	if _ai_task != -1:
		WorkerThreadPool.wait_for_task_completion(_ai_task)
		_ai_task = -1
	# End B3
	var evs: Array = core.act(seat, holder["action"])
	if evs.is_empty():
		push_error("AI made an illegal move: %s" % str(holder["action"]))
		evs = core.act(seat, legal[0])
	await process(evs)

func human_turn() -> void:
	Engine.time_scale = 1.0
	awaiting_human = true
	var legal: Array = core.legal(local_seat)
	var plays: Array = []
	var others: Array = []
	for a in legal:
		if a["type"] == "play":
			plays.append(a["card"])
		else:
			others.append(a)
	board.set_playable(plays, not plays.is_empty())
	hud.set_turn(local_seat)
	board.lock_select = plays.is_empty()      # a decision (bid, trump, double): no card lifts while it is open
	if plays.is_empty():
		board.select("")
	var ctx := prompt_ctx()
	hud.show_actions(others, ctx)
	board.hide_stock(_has_type(others, "pass"))      # the decision bar of the auction stands in front of the stock
	var kind: String = others[0]["type"] if not others.is_empty() else "play"
	if not plays.is_empty() and not others.is_empty():
		kind = "play_plus_" + String(others[0]["type"])
	if not shot_kinds.has(kind):
		shot_kinds[kind] = true
		await _shot("turn_" + kind)
	if not plays.is_empty() and not others.is_empty():
		hud.show_toast("Tap a card to lift it, tap again to play.", 1.6)
	_pending_action = {}
	if autoplay:
		_auto_human(legal, plays, others)
	while _pending_action.is_empty() or get_tree().paused: # B3: pause before applying a move.
		hud.ensure_prompt()      # the bid / trump / double buttons must still be there after a theme switch
		await get_tree().process_frame
	awaiting_human = false
	var act: Dictionary = _pending_action
	board.set_playable([], false)
	hud.hide_prompt()
	board.hide_stock(false)
	board.lock_select = false
	var evs: Array = core.act(local_seat, act)
	if evs.is_empty():
		hud.show_toast("That move is not allowed.")
		return
	board.select("")
	await process(evs)

static func _has_type(actions: Array, kind: String) -> bool:
	for a in actions:
		if a["type"] == kind:
			return true
	return false

func _auto_human(legal: Array, plays: Array, others: Array) -> void:
	await get_tree().create_timer(0.35 if not fast else 0.01).timeout
	var view: Dictionary = core.view(local_seat)
	var r := RandomNumberGenerator.new()
	r.seed = rng.randi()
	var pick: Dictionary = CoreLoader.ai_choose(view, legal, 1, r)
	var forced := _wanted(legal)
	if not forced.is_empty():
		pick = forced
	if pick["type"] == "play":
		# drive the real pointer path: tap to lift, tap again to play
		var c: Card3D = board.cards[pick["card"]]
		for k in range(6):
			if not _pending_action.is_empty():
				break
			var poly := c.screen_poly(board.cam)
			var virt := Vector2.ZERO
			var found := false
			for fx_ in [0.12, 0.2, 0.3, 0.45]:
				for fy_ in [0.12, 0.3, 0.5]:
					var q: Vector2 = poly[3] + (poly[0] - poly[3]) * fy_ + (poly[2] - poly[3]) * fx_
					if board.card_at(q) == pick["card"]:
						virt = q
						found = true
						break
				if found:
					break
			if not found:
				push_warning("autoplay: card %s is not clickable" % pick["card"])
				board.select(pick["card"])
				board.play_requested.emit(pick["card"])
				break
			var ev := InputEventMouseButton.new()
			ev.button_index = MOUSE_BUTTON_LEFT
			ev.position = virt * (Vector2(get_window().size) / board.view_size())
			ev.pressed = true
			Input.parse_input_event(ev)
			await get_tree().process_frame
			var ev2 := ev.duplicate()
			ev2.pressed = false
			Input.parse_input_event(ev2)
			await get_tree().create_timer(0.3 if not fast else 0.02).timeout
	else:
		hud.action_chosen.emit(pick)

## Debug: --want joker|seventh|reverse|single|double|marriage steers the autoplaying human into that situation.
func _wanted(legal: Array) -> Dictionary:
	if want == "":
		return {}
	var best_bid := {}
	var by_type := {}
	for a in legal:
		by_type[a["type"]] = a
		if a["type"] == "bid" and (best_bid.is_empty() or int(a["value"]) > int(best_bid["value"])):
			best_bid = a
	match want:
		"joker", "seventh", "reverse", "single":
			if not best_bid.is_empty():
				return best_bid
			for a in legal:
				if a["type"] == "trump" and String(a.get("mode", "")) == want:
					return a
			if want == "single" and by_type.has("single"):
				return by_type["single"]
		"double":
			if by_type.has("double"):
				return by_type["double"]
			if by_type.has("pass") and not by_type.has("play"):
				return by_type["pass"]
		"marriage":
			if by_type.has("marriage"):
				return by_type["marriage"]
	return {}

func _on_play_requested(id: String) -> void:
	if awaiting_human and _pending_action.is_empty():
		_pending_action = {"type": "play", "card": id}

func _on_action_chosen(a: Dictionary) -> void:
	if awaiting_human and _pending_action.is_empty():
		_pending_action = a

func reason_for(id: String) -> String:
	var led := ""
	if trick.size() > 0:
		led = FaceBank.suit_of(trick[0]["card"])
	var hand: Array = board.hands[local_seat]
	if led != "" and FaceBank.suit_of(id) != led:
		for c in hand:
			if FaceBank.suit_of(c) == led:
				return "You must follow suit: play a %s." % CoreName.suit_name(led)
	if ask_pending == local_seat and trump_known:
		return "You asked for trump, so you must play a trump."
	return "That card cannot be played now."

# --- events -----------------------------------------------------------------------------------------

func process(events: Array) -> void:
	# B3: persist the action before playing any of its animations.
	if checkpoint.is_valid() and not events.is_empty():
		checkpoint.call(events)
	var i := 0
	while i < events.size():
		var e: Dictionary = events[i]
		if e["type"] == "deal":
			# the four contiguous deal events of one round are one movement: never cross the auction, the trump choice or a double
			var batch := [e]
			while i + 1 < events.size() and events[i + 1]["type"] == "deal" and batch.size() < 4 and events[i + 1]["round"] == e["round"]:
				i += 1
				batch.append(events[i])
			await _deal_batch(batch)
		else:
			await _ev(e)
		i += 1
	# the leader of a trick holds the "Leads" tab until its card is played
	if core.phase == "play" and trick.is_empty() and core.turn() >= 0:
		lead_seat = core.turn()
		_update_roles()
	# keep the hand in step with the core, whatever the event details were
	var v: Dictionary = core.view(local_seat)
	if v.has("hand") and not board.hands[local_seat].is_empty():
		var want_hand: Array = v["hand"]
		var have: Array = board.hands[local_seat]
		if want_hand.size() != have.size() and board.hand_lock == false:
			push_warning("hand mismatch: core %s, table %s" % [str(want_hand), str(have)])

func _deal_batch(batch: Array) -> void:
	var round_n: int = batch[0]["round"]
	var seal_id := ""
	if round_n == 2 and bidder == local_seat:
		var tv := _trump_view()
		if String(tv.get("mode", "")) == "seventh":
			var card := String(tv.get("card", ""))
			for ev in batch:
				if ev["seat"] == local_seat and (ev["cards"] as Array).has(card):
					seal_id = card
	await _seq_run("deal%d" % round_n, -1, func(): await board.anim_deal_round(batch, seal_id))
	if seal_id != "":
		hud.set_peek_visible(true)
	if round_n == 1:
		stage = "bidding"
		_push_hand()
	await _shot("dealt_round%d" % round_n)

## Runs one block, with a frame sequence written to seq_dir when asked for (each rendered frame advances the clock by seq_step).
func _seq_run(tag: String, seat: int, run: Callable) -> void:
	var key := tag if seat < 0 else "%s_s%d" % [tag, seat]
	if seq_dir == "" or seq_done.has(key) or (seat < 0 and seq_done.size() > 40):
		await run.call()
		return
	seq_done[key] = true
	board.debug_step_ms = seq_step
	board.shot_cb = func(ms: float):
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("%s/%s_%04d.png" % [seq_dir, key, int(ms)])
	await run.call()
	board.debug_step_ms = 0.0
	board.shot_cb = Callable()

## "You double Kingfisher", "Doubles you", "Redoubles Tusker": who doubled whom, seen from this seat.
## The single hand offer that goes round: who decides now and what is at stake (S, the hand's own stake).
func _push_offer() -> void:
	if hud == null:
		return
	if offer_actor < 0:
		hud.set_single_offer({})
	else:
		hud.set_single_offer({"actor": offer_actor, "stake": _single_stake()})

func _single_stake() -> int:
	var v: Variant = core.rules.get("single_points", 6) if core != null else 6
	return int(v)

## The declaration (design/direction_1_4.md, "Clear one place"): one clock of 920 ms that sets the roles, announces who plays and who
## sits out, and clears the partner's place. The leader's turn is released by the next event, nothing waits again here.
func _single_declared(d: int) -> void:
	var r := (d + 2) % 4
	solo_seat = d
	offer_actor = -1
	awaiting_human = false
	board.set_playable([], false)
	board.lock_select = true
	board.select("")
	hud.set_peek_visible(false)
	hud.set_badge("none")
	hud.set_timer(-1, 0.0)
	hud.hide_bubbles()
	Audio.sfx("bid")
	hud.set_solo(d, r)
	_update_roles()
	_push_hand()
	var you_d := d == local_seat
	var you_r := r == local_seat
	var tail1 := " play alone" if you_d else " plays alone"
	var tail2 := (" sit out" if you_r else " sits out") + " · No trump"
	hud.sgl.clear_begin([tail1, tail2], [d, r])
	var hook := func(ms: float): hud.sgl.clear_frame(ms, board.reduced)
	await _seq_run("single", -1, func(): await board.anim_single_clear(r, bidder, hook))
	hud.sgl.clear_end()
	hud.set_sits_clear(true)
	board.lock_select = false
	if shots_dir != "" and not shot_kinds.has("single_cleared"):
		shot_kinds["single_cleared"] = true
		await _shot("single_cleared")

func _doubling_line(by: int, against: int, first: bool) -> String:
	var target := hud.who_is(against, "you")
	if by == local_seat:
		return "You %s %s" % ["double" if first else "redouble", target]
	return "%s %s" % ["Doubles" if first else "Redoubles", target]

func _name(seat: int) -> String:
	return "You" if seat == local_seat else gt.seat_name(seat)

func _total() -> int:
	return 29 if core.rules.get("last_trick", false) else 28

## Sides are always counted from the local seat: 0 = US (this seat and its partner), 1 = THEM. In local play that is seat % 2.
func rel_side(seat: int) -> int:
	return posmod(seat - local_seat, 2)

## A pair indexed by absolute side (seats 0/2, 1/3), turned so that index 0 is the local side.
func rel_pair(pair: Array) -> Array:
	return [pair[0], pair[1]] if local_seat % 2 == 0 else [pair[1], pair[0]]

func _recount() -> void:
	points = [0, 0]
	trick_wins = [0, 0]
	for idx in credited:
		var side: int = rel_side(int(credited[idx]["seat"]))
		points[side] += int(credited[idx]["points"])
		trick_wins[side] += 1

## The one place a trick's points reach the totals: idempotent, keyed by the trick number.
func credit_trick(idx: int, seat: int, pts: int) -> void:
	if credited.has(idx):
		return
	credited[idx] = {"seat": seat, "points": pts}
	_recount()
	_push_hand()

## Rebuilds the credited tricks from the core's history (resume).
func restore_credits(history: Array) -> void:
	credited = {}
	for k in history.size():
		credited[k] = {"seat": int(history[k]["seat"]), "points": int(history[k]["points"])}
	trick_idx = history.size()
	tricks_done = history.size()
	_recount()

## The compact last-trick line and the history sheet after a resume.
func restore_last(history: Array) -> void:
	last_trick = []
	last_info = {}
	hud.set_last({})
	if history.is_empty():
		return
	var r: Dictionary = history.back()
	var w: int = int(r["seat"])
	last_trick = (r["cards"] as Array).duplicate(true)
	var plain := "You" if w == local_seat else PlayerNames.fit(w, gt, gt.body_font, 32, 190.0)
	var pt := _pts_text(int(r["points"]), core.solo >= 0)
	last_info = {"side": rel_side(w), "who": plain, "pts": pt}
	hud.set_last({"side": rel_side(w), "text": "%s %s" % [plain, pt]})

## The public auction for the ledger and the centre panels: one model for local and online tables.
func auction_model() -> Dictionary:
	var holder := -1
	var high := 0
	for e: Dictionary in auction_log:
		if e["kind"] == "bid":
			holder = int(e["seat"])
			high = int(e["value"])
	var rules_now: Dictionary = core.rules if core != null else {}
	return {"log": auction_log.duplicate(true), "first": (dealer + 1) % 4, "dealer": dealer, "holder": holder, "high": high,
		"actor": -1 if not auction_award.is_empty() else auction_actor, "local": local_seat, "award": auction_award.duplicate(),
		"rules": {"forced_dealer": bool(rules_now.get("forced_dealer", false))}}

func _push_auction() -> void:
	if hud == null:
		return
	hud.set_auction(auction_model() if stage == "bidding" else {})

## Rebuilds the auction from the core's record (`auction` in a view): a resume or a reconnect replaces the list, no sound, no replay.
func restore_auction(list: Array, actor: int) -> void:
	auction_log = []
	auction_award = {}
	var high := 0
	for e: Dictionary in list:
		var kind := String(e.get("type", ""))
		if kind == "bid":
			var value := int(e.get("value", 0))
			var forced := bool(e.get("forced", false))
			auction_log.append({"seat": int(e["seat"]), "kind": "bid", "value": value, "forced": forced, "matched": high > 0 and value == high and not forced})
			high = value
		elif kind == "pass":
			auction_log.append({"seat": int(e["seat"]), "kind": "pass", "value": 0, "forced": false, "matched": false})
	auction_actor = actor
	_push_auction()

## What the HUD needs to word the local player's decision: the amount to beat, who holds it and a number that changes with every decision.
func prompt_ctx() -> Dictionary:
	decision_seq += 1
	return {"high": high_bid, "decision_id": decision_seq, "bidder": bidder, "doubler": doubler, "bid": high_bid,
		"stake": int(core.rules.get("single_points", 6)) if core != null else 6}

func _push_hand() -> void:
	if hud == null:
		return
	_push_auction()
	match stage:
		"first":
			hud.set_hand({"mode": "first", "strip": "First deal"})
			hud.set_contract({"visible": false})
		"bidding":
			hud.set_hand({"mode": "bidding", "strip": "Bidding"})
			hud.set_contract({"visible": false})
		"hand":
			var solo_on := solo_seat >= 0
			var side := rel_side(solo_seat if solo_on else bidder)
			hud.set_hand({"mode": "hand", "bid_side": side, "target": target, "total": _total(), "taken": points.duplicate(),
				"tricks": trick_wins.duplicate(), "solo": solo_on, "trick_no": mini(tricks_done + (0 if _hand_decided() else 1), 8)})
			hud.set_contract({"visible": true, "name": _name(solo_seat if solo_on else bidder), "bid": high_bid, "solo": solo_on,
				"points": points.duplicate(), "hide_trump": solo_on, "mult": mult, "side": rel_side(solo_seat) if solo_on else 0, "stake": _single_stake() if solo_on else 0,
					"doubler": hud.who_is(doubler, "You") if doubler >= 0 else ""})
		_:
			hud.set_hand({"mode": "none"})
			hud.set_contract({"visible": false})

## True once the core has ended the hand (all eight tricks, or the single hand stopped): the panel keeps the last trick number.
func _hand_decided() -> bool:
	return core != null and tricks_done > 0 and String(core.phase) in ["between", "match_over"]

func _update_roles() -> void:
	for s in range(4):
		var parts := PackedStringArray()
		if s == dealer and stage in ["first", "bidding"]:
			parts.append("Dealer")
		if s == bidder and stage == "hand" and solo_seat < 0:
			parts.append("Bidder")
		if s == lead_seat and stage == "hand":
			parts.append("Leads")
		if solo_seat >= 0 and s == (solo_seat + 2) % 4:
			parts.append("Sits out")
		hud.set_marker(s, " · ".join(parts))

func _shot(tag: String) -> void:
	if shots_dir == "":
		return
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	shot_n += 1
	var img := get_viewport().get_texture().get_image()
	img.save_png("%s/%02d_%s.png" % [shots_dir, shot_n, tag])
	if stop_after_reveal:
		if _stop_armed:
			print("STOP after shots")
			get_tree().quit()
		elif tag == "reveal":
			_stop_armed = true

func _delayed_shot(tag: String, after: float) -> void:
	if shots_dir == "":
		return
	await get_tree().create_timer(after * board.speed).timeout
	await _shot(tag)

func _pts_text(pts: int, solo_on: bool) -> String:
	if solo_on:
		return "+1 trick"
	return "+%d pt" % pts if pts == 1 else "+%d pts" % pts

func _ev(e: Dictionary) -> void:
	if log_events:
		print("EV ", e)
	hand_log.append(e)
	match e["type"]:
		"hand_start":
			hand_no += 1
			dealer = e["dealer"]
			bidder = -1
			solo_seat = -1
			high_bid = 0
			target = 0
			trump_suit = ""
			trump_known = false
			credited = {}
			tricks_done = 0
			trick_idx = 0
			auction_log = []
			auction_actor = -1
			auction_award = {}
			doubler = -1
			_recount()
			trick = []
			last_trick = []
			last_info = {}
			mult = 1
			ask_pending = -1
			lead_seat = -1
			stage = "first"
			hud.set_last({})
			hud.set_peek_visible(false)
			hud.set_badge("none")
			hud.hide_banner()
			hud.hide_bubbles()
			offer_actor = -1
			_push_offer()
			hud.set_solo(-1, -1)
			_update_roles()
			_push_hand()
			await board.dissolve_old()
			board.new_stock()
		"turn":
			hud.set_turn(e["seat"])
			if stage == "bidding":
				auction_actor = int(e["seat"])
				_push_auction()
			# the turn event ends its batch, so the phase of the core (or of the table's snapshot) is the phase of this turn
			if core != null and String(core.phase) == "single":
				offer_actor = int(e["seat"])
				_push_offer()
			elif offer_actor != -1:
				offer_actor = -1
				_push_offer()
		"bid":
			var s: int = e["seat"]
			var value := int(e["value"])
			var forced := bool(e.get("forced", false))
			auction_log.append({"seat": s, "kind": "bid", "value": value, "forced": forced, "matched": high_bid > 0 and value == high_bid and not forced})
			high_bid = value
			_push_auction()
			Audio.sfx("bid")
			await board.wait(0.45)
		"pass":
			auction_log.append({"seat": int(e["seat"]), "kind": "pass", "value": 0, "forced": false, "matched": false})
			_push_auction()
			Audio.sfx("pass")
			await board.wait(0.4)
		"bid_won":
			bidder = e["seat"]
			high_bid = e["value"]
			target = e["value"]
			auction_award = {"seat": bidder, "value": high_bid}      # the winner stays on the table for the existing 300 ms
			_push_auction()
			await board.wait(0.3)
			auction_award = {}
			stage = "hand"
			_update_roles()
			_push_hand()
			await _shot("bid_won")
		"trump_set":
			var s4: int = e["seat"]
			var tv := _trump_view() if s4 == local_seat else {}
			if String(tv.get("mode", "")) != "seventh":
				await board.anim_seal(s4)
				if s4 == local_seat:
					hud.set_peek_visible(true)
			hud.set_badge("hidden")
			_push_hand()
			await _shot("sealed")
		"double":
			doubler = int(e["seat"])
			hud.bubble(doubler, _doubling_line(doubler, bidder, true))
			mult = 2
			_push_hand()
			await board.wait(0.6)
		"redouble":
			hud.bubble(int(e["seat"]), _doubling_line(int(e["seat"]), doubler, false))
			mult = 4
			_push_hand()
			await board.wait(0.6)
		"single":
			await _single_declared(int(e["seat"]))
		"ask":
			ask_pending = e["seat"]
			Audio.sfx("ask")
			hud.bubble(e["seat"], "Show the trump!")
			_delayed_shot("ask", 0.2)
			await board.wait(0.7)
		"reveal":
			trump_suit = String(e.get("suit", ""))
			trump_known = true
			hud.set_peek_visible(false)
			var owner: int = e["seat"]
			hud.hide_bubbles()
			_delayed_shot("reveal", 0.5)
			await board.anim_reveal(owner, String(e.get("card", "")), trump_suit, String(e.get("mode", "suit")))
			if String(e.get("mode", "suit")) != "seventh":
				hud.set_badge("shown", trump_suit, String(e.get("mode", "suit")))
			else:
				hud.set_badge("shown", String(e.get("suit", "")), "")
			_push_hand()
		"play":
			var s5: int = e["seat"]
			if lead_seat >= 0:
				lead_seat = -1
				_update_roles()
			await board.anim_play(s5, e["card"])
			trick.append({"seat": s5, "card": e["card"]})
			if trick.size() == 4:
				if log_events:
					var sizes := []
					for t in trick:
						var cs: Vector2 = board.measure(board.cards[t["card"]])
						sizes.append("seat %d %dx%d" % [t["seat"], roundi(cs.x), roundi(cs.y)])
					print("TRICK SIZES ", ", ".join(sizes))
				await _shot("trick_complete")
		"marriage":
			var s6: int = e["seat"]
			hud.bubble(s6, "Marriage!")
			_delayed_shot("marriage_header", 0.15)
			var old_t := target
			target = int(e.get("target", target))
			hud.marriage_header(old_t, target, board.reduced)
			_push_hand()
			var pair := ["K" + trump_suit, "Q" + trump_suit]
			if trump_suit != "" and board.cards.has(pair[0]) and board.cards.has(pair[1]):
				_delayed_shot("marriage", 0.9)
				await board.anim_marriage(s6, pair)
		"trick_won":
			await _award(e)
		"redeal":
			stage = "none"
			_push_hand()
			hud.set_badge("none")
			hud.set_peek_visible(false)
			hud.hide_bubbles()
			_delayed_shot("redeal", 0.4)
			hud.show_toast(String(REDEAL_REASONS.get(String(e.get("reason", "")), "New deal.")), 2.4)
			await board.dissolve_old()
			board.hide_all_cards()
			lead_seat = -1
			_update_roles()
		"hand_end":
			await _hand_end(e)
		"match_end":
			await _match_end(e)

## The trick award: the winning card collects the packet, the taker pockets it, and the side is credited once at 820 ms.
func _award(e: Dictionary) -> void:
	var w: int = e["seat"]
	var idx := trick_idx
	trick_idx += 1
	var pts: int = int(e.get("points", 0))
	var side := rel_side(w)
	var solo_on := solo_seat >= 0
	var font: Font = gt.body_font
	var who_text := "You won" if w == local_seat else PlayerNames.fit(w, gt, font, 42, 290.0 - font.get_string_size(" won", HORIZONTAL_ALIGNMENT_LEFT, -1, 42).x) + " won"
	var pt_text := _pts_text(pts, solo_on)
	var plain := "You" if w == local_seat else PlayerNames.fit(w, gt, font, 32, 190.0)
	last_trick = trick.duplicate(true)
	trick = []
	ask_pending = -1
	var info := {"side": side, "who": plain, "pts": pt_text}
	hud.set_last({})
	hud.award_begin(w, side, who_text, pt_text)
	hud.hide_bubbles()
	if lead_seat >= 0:
		lead_seat = -1
		_update_roles()
	var cue := {"credited": false}
	await _seq_run("award", w, func():
		await board.anim_trick_award(w, func(ms: float):
			hud.award_frame(ms, board.reduced)
			if ms >= 820.0 and not cue["credited"]:
				cue["credited"] = true
				if not board.block_skipped and not board.reduced:
					Audio.sfx("play", -8.0)
				credit_trick(idx, w, pts)))
	credit_trick(idx, w, pts)      # a no-op unless the block never reached 820 ms
	tricks_done = idx + 1
	hud.award_end()
	last_info = info
	hud.set_last({"side": side, "text": "%s %s" % [plain, pt_text]})
	leader = w
	if tricks_done < 8 and not (core.phase == "between" or core.phase == "match_over"):
		lead_seat = w
	_push_hand()
	_update_roles()
	if shots_dir != "" and shot_kinds.get("after_award", 0) < 2:
		shot_kinds["after_award"] = shot_kinds.get("after_award", 0) + 1
		await _shot("after_award")

func _hand_end(e: Dictionary) -> void:
	score = rel_pair(e["score"])
	if rel_pair(e["points"]) != points:
		push_error("hand points on the table %s differ from the core %s" % [str(points), str(e["points"])])
	var made: bool = e["made"]
	var bid_side: int = int(e.get("scorer", bidder % 2 if bidder >= 0 else 0))
	var local_side := local_seat % 2
	var ours := bid_side == local_side
	var title := ""
	if ours:
		title = "You made it!" if made else "You went down"
	else:
		title = "They made it" if made else "They went down!"
	Audio.sfx("win_hand" if (made == ours) else "lose_hand")
	var pts: Array = e["points"]
	var sub := "Target %d  ·  You took %d, they took %d" % [e["target"], pts[local_side], pts[1 - local_side]]
	var d: int = e["delta"]
	var sizes := []
	if solo_seat >= 0:
		# a single hand: the result is counted in tricks and in game points of the declarer's side, nothing else
		var dside := rel_side(solo_seat)
		var who := "You" if solo_seat == local_seat else PlayerNames.fit(solo_seat, gt, gt.body_font, 38, 330.0)
		title = "All eight!" if made else "Single hand stopped"
		sub = "%s %s won %d of 8 tricks\n%s %s%d game points" % [SIDE_MARK[dside], who, trick_wins[dside], "US" if dside == 0 else "THEM", "+" if d > 0 else "−", absi(d)]
		sizes = [48, 38, 34]
	else:
		sub += "\n%s %s %d game point%s" % ["Your side" if ours else "Their side", "wins" if d > 0 else "loses", absi(d), "" if absi(d) == 1 else "s"]
	await board.wait(0.6)
	_continue = false # B3: accept input as soon as the result button appears.
	hud.set_score(score, animate_score)      # the match strip changes on hand_end only
	hud.show_banner(title, sub, "Match result" if core.phase == "match_over" and checkpoint.is_valid() else "Next hand", true, "", true, sizes)
	await board.wait(1.0)
	await _shot("hand_end")
	await _wait_continue()
	hud.hide_banner()

## The player taps the result button (autoplay: a short pause). Online play overrides this: the table does not wait.
func _wait_continue() -> void:
	if autoplay:
		await board.wait(0.5)
	else:
		while not _continue or get_tree().paused: # B3
			hud.ensure_banner()      # whatever happened to the HUD meanwhile (a theme switch), the result keeps its button
			await get_tree().process_frame

func _match_button() -> String:
	return "New match"

func _match_end(e: Dictionary) -> void:
	var win: int = e["winner"]
	Audio.sfx("win_match" if win == local_seat % 2 else "lose_match")
	_continue = false # B3: accept input as soon as the result button appears.
	hud.show_banner("You win the match!" if win == local_seat % 2 else "They win the match", "Final score  You %d  ·  They %d" % [score[0], score[1]], _match_button(), true)
	await _shot("match_end")
	finished = true
	if not autoplay:
		while not _continue or get_tree().paused: # B3
			hud.ensure_banner()
			await get_tree().process_frame
