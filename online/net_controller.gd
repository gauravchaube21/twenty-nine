extends GameController
## The controller for a table with other people (P2). The rules run on the owner's phone; this phone shows what the host sends,
## in order and without ever waiting for it: a move of the local player is shown at once (the host confirms it a moment later),
## and a phone that is behind plays the events faster until it has caught up.

signal table_over(choice: String)     # "again" | "lobby" after a match
signal noticed(text: String)          # a short message shown on the table (the scripted check logs them)

var net                               # NetTable
var _opt := {}                        # the card shown at once, not yet confirmed by the host: {id}
var _turn_done := -1                  # revision whose move this phone already made
var _second := false
var _timer_t := 0.0
var left := false
var _think := RandomNumberGenerator.new()
var _quiet_until := 0                 # a change of owner makes everybody reconnect: no "is back" for a moment
var _host_seen := -2


func setup(t: GameTheme, b: Board3D, h: Hud, f: Fx, fb: Fx) -> void:
	super.setup(t, b, h, f, fb)
	hud.continue2_pressed.connect(func(): _second = true)
	_think.randomize()


func run_net(adapter) -> void:
	net = adapter
	var cmd := OS.get_cmdline_user_args()
	if cmd.has("--net-want") and cmd.size() > cmd.find("--net-want") + 1:
		want = cmd[cmd.find("--net-want") + 1]      # debug: steer the scripted player (see GameController._wanted)
	core = adapter
	level = 1
	net.peers_changed.connect(_peers_changed)
	net.rejected.connect(_rejected)
	net.link_changed.connect(func(on: bool):
		_quiet_until = Time.get_ticks_msec() + 4000
		if not on:
			_toast("Connection lost. Trying to get back.", 3.0))
	Audio.play_music(gt.id)
	_apply_people(net.players())
	while not left:
		while get_tree().paused:
			await get_tree().process_frame
		if not net.queue.is_empty():
			var snap: Dictionary = net.queue.pop_front()
			net.show(snap)
			if snap.restore:
				_opt = {}
				_turn_done = -1
				await restore_from_view(snap.view)
			else:
				await _show_snapshot(snap)
		elif net.my_move_pending() and _turn_done != net.revision:
			await human_turn()
		else:
			await get_tree().process_frame


## Plays one batch of the host. A bot's move waits a moment (the host's bots answer at once), unless this phone is behind.
func _show_snapshot(snap: Dictionary) -> void:
	var host_now := int(snap.lobby.get("host", -1))
	if _host_seen != -2 and host_now != _host_seen:
		_quiet_until = Time.get_ticks_msec() + 6000
	_host_seen = host_now
	var age := Time.get_ticks_msec() - int(snap.t)
	var behind: bool = age > 1800 or net.queue.size() >= 3
	if not behind and not fast and _bot_acts(snap):
		var think := _think.randf_range(0.35, 0.7)
		var t0 := Time.get_ticks_msec()
		var gen := board.skip_gen
		while Time.get_ticks_msec() - t0 < think * 1000.0 * board.speed and gen == board.skip_gen and net.queue.size() < 3:
			await get_tree().process_frame
	var base_speed := board.speed
	if behind:
		board.speed = minf(base_speed, 0.2)
	await process(snap.events)
	board.speed = base_speed if behind else board.speed


func _bot_acts(snap: Dictionary) -> bool:
	var players: Array = snap.lobby.get("players", [])
	for e: Dictionary in snap.events:
		if e.type in ["play", "bid", "pass", "trump_set", "double", "redouble", "skip", "ask", "marriage", "single"]:
			var s := int(e.seat)
			return s != local_seat and s < players.size() and players[s].get("status") != "human"
	return false


# --- the local player's move ----------------------------------------------------------------------------

func human_turn() -> void:
	Engine.time_scale = 1.0
	_turn_done = net.revision
	awaiting_human = true
	var legal: Array = net.legal_now.duplicate(true)
	var plays: Array = []
	var others: Array = []
	for a in legal:
		if a["type"] == "play":
			plays.append(a["card"])
		else:
			others.append(a)
	board.set_playable(plays, not plays.is_empty())
	hud.set_turn(local_seat)
	board.lock_select = plays.is_empty()
	if plays.is_empty():
		board.select("")
	hud.show_actions(others, prompt_ctx())
	board.hide_stock(_has_type(others, "pass"))
	var kind: String = others[0]["type"] if not others.is_empty() else "play"
	if not plays.is_empty() and not others.is_empty():
		kind = "play_plus_" + String(others[0]["type"])
	if not shot_kinds.has(kind):
		shot_kinds[kind] = true
		await _shot("turn_" + kind)
	_pending_action = {}
	if autoplay:
		_auto_human(legal, plays, others)
	var revision: int = net.revision
	while (_pending_action.is_empty() or get_tree().paused) and net.queue.is_empty() and net.revision == revision and not left:
		await get_tree().process_frame
	awaiting_human = false
	board.set_playable([], false)
	hud.hide_prompt()
	board.hide_stock(false)
	board.lock_select = false
	if _pending_action.is_empty():
		return                      # the clock ran out and a bot moved for us, or the table changed: the queue shows it
	var act: Dictionary = _pending_action
	_pending_action = {}
	if not net.act(act):
		hud.show_toast("Not connected. Trying to get back.", 2.5)
		_turn_done = -1
		return
	if act.type == "play":
		_opt = {"id": String(act.card)}
		board.select("")
		await board.anim_play(local_seat, act.card)
	else:
		board.select("")


func _toast(text: String, life := 2.4) -> void:
	hud.show_toast(text, life)
	noticed.emit(text)


func _rejected(reason: String) -> void:
	_toast(_friendly(reason), 2.4)
	if not _opt.is_empty():
		board.undo_play(local_seat, String(_opt.id))
		_opt = {}
		_turn_done = -1
		board.queued_id = ""


func _friendly(reason: String) -> String:
	return load("res://online/play.gd").friendly(reason)


# --- events ------------------------------------------------------------------------------------------------

func _ev(e: Dictionary) -> void:
	match e["type"]:
		"hand_start":
			_opt = {}
		"play":
			var s: int = e["seat"]
			if s != local_seat:
				board.claim(s, String(e["card"]))
			elif not _opt.is_empty():
				var shown_id: String = _opt.id
				_opt = {}
				if shown_id == String(e["card"]):
					# shown at once when it was played; only the bookkeeping is left
					hand_log.append(e)
					if lead_seat >= 0:
						lead_seat = -1
						_update_roles()
					trick.append({"seat": s, "card": e["card"]})
					if trick.size() == 4:
						await _shot("trick_complete")
					return
				board.undo_play(local_seat, shown_id)      # a bot moved for us when the clock ran out
		"marriage":
			var s2: int = e["seat"]
			if s2 != local_seat and trump_suit != "":
				board.claim(s2, "K" + trump_suit)
				board.claim(s2, "Q" + trump_suit)
		"reveal":
			var owner: int = e["seat"]
			if owner != local_seat and String(e.get("mode", "")) == "seventh":
				board.claim(owner, String(e.get("card", "")))
	await super._ev(e)


## The hand and the contract of the table before this phone looked: the first state of a phone that joined late or came back.
func restore_from_view(v: Dictionary) -> void:
	var tv: Dictionary = v.get("trump", {})
	hand_no = maxi(hand_no, 1)
	dealer = int(v.dealer)
	bidder = int(v.bidder)
	solo_seat = int(v.solo)
	high_bid = int(v.bid)
	target = int(v.target)
	trump_suit = String(tv.get("suit", ""))
	trump_known = bool(tv.get("revealed", false))
	trick = (v.trick as Array).duplicate(true)
	mult = int(v.stake)
	ask_pending = int(v.asked_by)
	score = rel_pair(v.score)
	var history_: Array = v.history
	leader = int(trick[0].seat) if not trick.is_empty() else (int(history_.back().seat) if not history_.is_empty() else (solo_seat if solo_seat >= 0 else (dealer + 1) % 4))
	restore_credits(history_)
	restore_last(history_)
	var phase_: String = String(v.phase)
	stage = "bidding" if phase_ == "auction" else ("hand" if bidder >= 0 and phase_ != "between" else "none")
	lead_seat = int(v.turn) if phase_ == "play" and trick.is_empty() else -1
	restore_auction(v.get("auction", []) if phase_ == "auction" else [], int(v.turn) if phase_ == "auction" else -1)
	# the table
	board.new_stock()
	board.hands = [[], [], [], []]
	var sizes: Array = v.hand_sizes
	var dealt := 0
	var sitting := (solo_seat + 2) % 4 if solo_seat >= 0 else -1      # a single hand: the partner's place is empty, its cards only counted
	for s in range(4):
		var ids: Array = []
		if s == local_seat:
			ids = (v.hand as Array).duplicate()
		else:
			for i in range(int(sizes[s])):
				ids.append("hid_%d" % (s * 10 + i))
		for id in ids:
			var taken := _take(String(id), s)
			if s == sitting:
				taken.visible = false
			else:
				board.hands[s].append(String(id))
		dealt += int(sizes[s])
	var sealed_now: bool = phase_ in ["double", "redouble", "single", "play"] and solo_seat < 0 and not trump_known
	var seal: Card3D = null
	if sealed_now and bidder == local_seat and String(tv.get("mode", "")) == "seventh" and String(tv.get("card", "")) != "":
		seal = _take(String(tv.card), bidder)       # already counted in hand_sizes
	board.sort_hand(local_seat, false)
	board.relayout(false)
	for play: Dictionary in trick:
		var card: Card3D = _take(String(play.card), int(play.seat))
		card.global_transform = board.trick_xf(int(play.seat), board.table_cards.size())
		board.table_cards.append(card)
		board.played_by[int(play.seat)] = String(play.card)
		dealt += 1
	for r: Dictionary in history_:
		dealt += (r.cards as Array).size()
	if sealed_now:
		var s_card: Card3D = seal if seal != null else board.marker
		s_card.visible = false
		s_card.hand_space = true
		board.sealed_card = s_card
	while board.stock.size() > 32 - dealt:
		var gone: Card3D = board.stock.pop_back()
		gone.visible = false
	board._layout_stock()
	hud.set_peek_visible(sealed_now and bidder == local_seat and (String(tv.get("mode", "")) != "seventh" or String(tv.get("card", "")) != ""))
	if solo_seat >= 0 or String(tv.get("mode", "")) == "single":
		hud.set_badge("none")
	elif trump_known:
		var m := String(tv.get("mode", ""))
		hud.set_badge("shown", trump_suit, m if m != "suit" and m != "seventh" else "")
	elif sealed_now:
		hud.set_badge("hidden")
	else:
		hud.set_badge("none")
	hud.hide_banner()
	hud.hide_bubbles()
	offer_actor = int(v.turn) if phase_ == "single" else -1
	_push_offer()
	hud.set_solo(solo_seat, sitting)
	hud.set_sits_clear(true)
	_update_roles()
	_push_hand()
	hud.set_score(score, false)
	hud.set_turn(int(v.turn))
	_apply_people(net.players())


func _take(id: String, seat: int) -> Card3D:
	var card := board.take_from_stock()
	board.assign(card, id)
	card.seat_owner = seat
	card.visible = true
	return card


# --- the end of a hand and of a match ------------------------------------------------------------------------

## The host starts the next hand by itself: the result stays for a few seconds, or until the player taps, and never holds the others.
func _wait_continue() -> void:
	_continue = false
	var t0 := Time.get_ticks_msec()
	while not _continue and not left and Time.get_ticks_msec() - t0 < 5200 and net.queue.size() < 2:
		await get_tree().process_frame
		if autoplay and Time.get_ticks_msec() - t0 > 700:
			break


func _match_end(e: Dictionary) -> void:
	var win: int = e["winner"]
	Audio.sfx("win_match" if win == local_seat % 2 else "lose_match")
	_continue = false
	_second = false
	hud.show_banner("You win the match!" if win == local_seat % 2 else "They win the match",
		"Final score  You %d  ·  They %d" % [score[0], score[1]], "Play again", true, "Back to the lobby")
	await _shot("match_end")
	finished = true
	while not _continue and not _second and not left:
		await get_tree().process_frame
		if autoplay and "--net-end-wait" in OS.get_cmdline_user_args():
			pass
	hud.hide_banner()
	if left:
		return
	left = true
	table_over.emit("again" if _continue else "lobby")


# --- people at the table --------------------------------------------------------------------------------------

func _peers_changed(players: Array, old: Array) -> void:
	_apply_people(players)
	if Time.get_ticks_msec() < _quiet_until:
		return
	for s in range(mini(players.size(), old.size())):
		var p: Dictionary = players[s]
		var o: Dictionary = old[s]
		var who := String(p.get("name", ""))
		if who == "" or s == local_seat:
			continue
		var was := String(o.get("status", ""))
		var now := String(p.get("status", ""))
		if now == "bot" and was in ["human", "grace"]:
			_toast("%s left, a bot plays" % who, 3.2)
		elif now == "human" and was in ["grace", "bot"] and String(o.get("name", "")) == who:
			_toast("%s is back" % who, 3.0)
		elif now == "human" and was == "bot" and String(o.get("name", "")) == "":
			_toast("%s joined" % who, 3.0)


func _apply_people(players: Array) -> void:
	var kinds := {}
	var names := {}
	for s in range(mini(players.size(), 4)):
		var p: Dictionary = players[s]
		if String(p.get("name", "")) != "":
			names[s] = String(p.name)
		var st := String(p.get("status", "bot"))
		kinds[s] = "human" if st == "human" else ("away" if st == "grace" else "bot")
	kinds[local_seat] = "human"
	gt.human_names = names
	hud.set_seat_kinds(kinds)
	hud.refresh_names()
	if core != null and not core.shown.is_empty():
		restore_last(core.history)


func refresh_after_switch() -> void:
	super.refresh_after_switch()
	if net != null:
		_apply_people(net.players())


## The calm turn timer: in the last 15 seconds of a person's turn, a thin line round the portrait (or under the plate).
func _process(dt: float) -> void:
	if net == null or left:
		return
	net.poll_link()
	_timer_t += dt
	if _timer_t < 0.1:
		return
	_timer_t = 0.0
	if not net.queue.is_empty() or not net.connected or net.shown.is_empty():
		hud.set_timer(-1, 0.0)
		return
	var seat_: int = net.turn()
	var players: Array = net.lobby.get("players", [])
	var left_ms: int = net.deadline_ms - Time.get_ticks_msec()
	if seat_ >= 0 and seat_ < players.size() and players[seat_].get("status") == "human" and left_ms <= 15000:
		hud.set_timer(seat_, float(maxi(left_ms, 0)) / 15000.0)
	else:
		hud.set_timer(-1, 0.0)
