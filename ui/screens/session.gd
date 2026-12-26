extends Node

signal pause_requested
signal theme_requested(id: String)
signal done
signal speed_changed
signal names_requested

var board: Board3D
var hud: Hud
var ctl: GameController
var fx: Fx
var fx_back: Fx
var options

var online := false         # a table with other people: the menu never pauses it

## `seat` is the seat that sits at the bottom (0 in local play); `ctl_script` replaces the controller of local play (online tables).
func setup(skin: GameTheme, settings, checkpoint: Callable, seat := 0, ctl_script: Script = null) -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	process_priority = 30
	options = settings
	online = ctl_script != null
	board = Board3D.new()
	add_child(board)
	board.local_seat = seat
	board.setup(skin)

	var ui := CanvasLayer.new()
	ui.layer = 10
	add_child(ui)
	hud = Hud.new()
	ui.add_child(hud)
	hud.setup(skin, board)
	hud.set_score([0, 0], false)

	var effects := CanvasLayer.new()
	effects.layer = 11
	add_child(effects)
	fx = Fx.new()
	effects.add_child(fx)
	fx.setup(skin)

	var behind := CanvasLayer.new()      # behind the 3D cards: the reveal decoration frames the card, never covers it
	behind.layer = -2
	add_child(behind)
	fx_back = Fx.new()
	behind.add_child(fx_back)
	fx_back.setup(skin)

	ctl = ctl_script.new() if ctl_script != null else GameController.new()
	ctl.local_seat = seat
	add_child(ctl)
	ctl.setup(skin, board, hud, fx, fx_back)
	ctl.checkpoint = checkpoint
	ctl.switch_cb = func(id: String): theme_requested.emit(id)
	ctl.session_finished.connect(func(): done.emit())
	ctl.log_events = OS.get_cmdline_user_args().has("--log")
	ctl.fast = OS.get_cmdline_user_args().has("--fast")
	ctl.autoplay = OS.get_cmdline_user_args().has("--auto")   # debug: the human seat plays itself
	hud.menu_pressed.connect(func(): pause_requested.emit())
	hud.set_names_hold(not online)
	hud.names_requested.connect(func(): names_requested.emit())
	hud.speed_pressed.disconnect(ctl.cycle_speed)
	board.local_seat = ctl.local_seat
	hud.speed_pressed.connect(func(): speed_changed.emit())
	apply_settings()

func apply_settings() -> void:
	board.reduced = options.values.reduced_motion
	board.speed = 0.2 if ctl.fast else options.duration()
	hud.set_speed_level(options.values.speed)
	hud.mirror_tools = options.values.left_buttons
	hud._layout()
	var motion: bool = not options.values.reduced_motion
	ctl.animate_score = motion
	fx.visible = motion
	fx_back.visible = motion
	board.backdrop.set_process(motion)
	board.backdrop.quiet = not motion
	if board.backdrop.amb != null:
		board.backdrop.amb.queue_redraw()
	if board.backdrop.rain != null:
		board.backdrop.rain.visible = motion
	for card in board.all_cards:
		card.set_id(card.id, board.theme)

func _process(_delta: float) -> void:
	if options.values.reduced_motion:
		hud.pulse = 0.0

func restore_table() -> void:
	var game: TwentyNine = ctl.core
	ctl.hand_no = 1
	ctl.dealer = game.dealer
	ctl.bidder = game.bidder
	ctl.solo_seat = game.solo
	ctl.high_bid = game.bid
	ctl.target = game.target
	ctl.trump_suit = game.trump_suit
	ctl.trump_known = game.revealed
	ctl.trick = game.trick.duplicate(true)
	ctl.leader = game.trick[0].seat if not game.trick.is_empty() else (
		game.history.back().seat if not game.history.is_empty() else (
			game.solo if game.solo >= 0 else (game.dealer + 1) % 4))
	ctl.ask_pending = game.asked_by
	ctl.mult = game.stake
	ctl.score = game.score.duplicate()
	ctl.restore_credits(game.history)       # the hand's points come from the finished tricks, never counted twice
	ctl.restore_last(game.history)
	ctl.stage = "bidding" if game.phase == "auction" else ("hand" if game.bidder >= 0 and game.phase != "between" else "none")
	ctl.lead_seat = game.turn() if game.phase == "play" and game.trick.is_empty() else -1
	ctl.restore_auction(game.auction if game.phase == "auction" else [], game.turn() if game.phase == "auction" else -1)

	var local: int = ctl.local_seat
	board.new_stock()
	board.hands = game.hands.duplicate(true)
	var hidden_card: Card3D = null
	if game.mode == "seventh" and not game.revealed and game.indicator != "" and game.bidder != local:
		board.hands[game.bidder].append(game.indicator)      # an opponent's withheld seventh card sits in their fan until the reveal
	var sitting := (game.solo + 2) % 4 if game.solo >= 0 else -1      # the partner of a single-hand declarer: the cards stay in the game, not on the table
	for seat in range(4):
		for id in board.hands[seat]:
			var card := take_card(id, seat)
			if seat == sitting:
				card.visible = false
		if seat == sitting:
			board.hands[seat] = []
	board.sort_hand(local, false)
	board.relayout(false)
	for play in game.trick:
		var card: Card3D = board.cards[play.card] if board.cards.has(play.card) else take_card(play.card, play.seat)
		card.global_transform = board.trick_xf(play.seat, board.table_cards.size())
		board.table_cards.append(card)
		board.played_by[play.seat] = play.card
	if not game.mode.is_empty() and game.mode != "single" and not game.revealed:
		var seal := board.marker
		if game.mode == "seventh" and game.indicator != "" and game.bidder == local:
			seal = take_card(game.indicator, game.bidder)
		seal.visible = false
		seal.hand_space = true
		board.sealed_card = seal
		hud.set_peek_visible(game.bidder == local and not (game.mode == "seventh" and game.indicator == ""))
	# what is left in the stock is the undealt part of the deck; finished tricks are gone
	while board.stock.size() > game.stock.size():
		var gone: Card3D = board.stock.pop_back()
		gone.visible = false
	board._layout_stock()
	if game.mode == "single" or game.solo >= 0:
		hud.set_badge("none")
	elif game.revealed:
		hud.set_badge("shown", game.trump_suit, game.mode if game.mode != "suit" and game.mode != "seventh" else "")
	elif not game.mode.is_empty():
		hud.set_badge("hidden")
	ctl.offer_actor = game.turn() if game.phase == "single" else -1
	ctl._push_offer()
	hud.set_solo(game.solo, sitting)
	hud.set_sits_clear(true)
	ctl._update_roles()
	ctl._push_hand()
	hud.set_score(ctl.score, false)
	hud.set_turn(game.turn())

func take_card(id: String, seat: int) -> Card3D:
	var card := board.take_from_stock()
	board.assign(card, id)
	card.seat_owner = seat
	return card

## Live theme switch (the one path, used by the table button, the pause menu and the settings): the new theme
## is already loaded with its faces; the cards turn over in a wave, the backdrop cross-fades, the state is untouched.
func switch_theme(nt: GameTheme) -> void:
	if board.switching:
		return
	ctl.gt = nt
	fx.setup(nt)
	fx_back.setup(nt)
	hud.rebuild(nt)
	apply_settings()
	ctl.refresh_after_switch()
	await board.switch_theme(nt)
	ctl.refresh_after_switch()
