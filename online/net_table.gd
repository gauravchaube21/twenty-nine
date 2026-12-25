extends RefCounted
## Adapter between a SessionGuest and the table (P2). It stands in for the rules engine where the controller asks "core":
## it answers view(), turn(), legal() and the fields phase, rules, history and solo from the state message of the batch that is
## being shown, exactly as the engine would after that batch. Every state message of the host is one snapshot in `queue`,
## so a phone that is behind plays the events in order and catches up; one that has nothing to play follows at once.
## Other people's cards are only counted by the host: the adapter gives them placeholder ids ("hid_0"..) until they are played.

signal snapshot_ready
signal peers_changed(players: Array, old: Array)
signal rejected(reason: String)
signal link_changed(connected: bool)

var guest
var queue: Array = []              # snapshots not yet shown: {events, view, legal, turn_ms, t, rev, lobby, restore}
var phase := "idle"
var rules: Dictionary = {}
var history: Array = []
var solo := -1
var seat := 0                      # the seat of this phone
var lobby: Dictionary = {}
var revision := -1                 # of the newest snapshot (shown or not)
var legal_now: Array = []          # legal actions at the newest snapshot
var deadline_ms := 0               # when the clock of the newest snapshot's turn runs out (this phone's clock)
var shown: Dictionary = {}         # the snapshot being shown now
var connected := true
var _hid := 0
var _last_rev := -1
var _players: Array = []


func _init(guest_: Object) -> void:
	guest = guest_
	seat = int(guest.view.get("seat", 0)) if not guest.view.is_empty() else 0
	guest.events.connect(_on_events)
	guest.your_turn.connect(_on_turn)
	guest.peer_changed.connect(_on_peers)
	guest.error.connect(_on_error)
	_players = guest.lobby.get("players", []).duplicate(true)


func detach() -> void:
	for pair: Array in [[guest.events, _on_events], [guest.your_turn, _on_turn], [guest.peer_changed, _on_peers], [guest.error, _on_error]]:
		if pair[0].is_connected(pair[1]):
			pair[0].disconnect(pair[1])


# --- what the controller asks of "core" ------------------------------------------------------

func turn() -> int:
	return int(shown.get("view", {}).get("turn", -1))


func view(_seat: int) -> Dictionary:
	return shown.get("view", {})


func legal(for_seat: int) -> Array:
	return shown.get("legal", []) if for_seat == seat else []


# --- snapshots ---------------------------------------------------------------------------------------

func _on_events(list: Array) -> void:
	_push(_convert(list), false)


func _on_turn(_legal: Array) -> void:
	poll_link()


## Called every frame by the controller: is the link up, and did the host move on while we were away (a state without events and a
## new revision = we came back after a gap or after a change of owner: show the table as it is, without replaying)?
func poll_link() -> void:
	var up: bool = guest.joined
	if up != connected:
		connected = up
		link_changed.emit(up)
	if up and guest.revision >= 0 and guest.revision != _last_rev and not guest.view.is_empty():
		_push([], true)


func _push(events: Array, restore: bool) -> void:
	var view_: Dictionary = guest.view.duplicate(true)
	if view_.is_empty():
		return
	seat = int(view_.get("seat", seat))
	_last_rev = int(guest.revision)
	revision = _last_rev
	legal_now = guest.legal.duplicate(true)
	deadline_ms = Time.get_ticks_msec() + int(guest.turn_ms)
	if restore:
		queue.clear()            # what is still waiting is older than this state
	queue.append({
		"events": events, "view": view_, "legal": legal_now.duplicate(true), "turn_ms": int(guest.turn_ms),
		"t": Time.get_ticks_msec(), "rev": _last_rev, "lobby": guest.lobby.duplicate(true), "restore": restore,
	})
	snapshot_ready.emit()


func _convert(list: Array) -> Array:
	var out: Array = []
	for e: Dictionary in list:
		if e.type == "hand_start":
			_hid = 0
		if e.type == "deal" and not e.has("cards"):
			var cards: Array = []
			for _i in range(int(e.get("count", 0))):
				cards.append("hid_%d" % _hid)
				_hid += 1
			out.append({"type": "deal", "seat": e.seat, "round": e.round, "cards": cards})
		else:
			out.append(e)
	return out


## The controller starts showing a snapshot: from now on "core" answers as the engine would right after its batch.
func show(snap: Dictionary) -> void:
	shown = snap
	var v: Dictionary = snap.view
	phase = String(v.get("phase", "idle"))
	rules = v.get("rules", {})
	history = v.get("history", [])
	solo = int(v.get("solo", -1))
	lobby = snap.lobby


## True when everything the host sent has been shown and it is this seat's move.
func my_move_pending() -> bool:
	return queue.is_empty() and not legal_now.is_empty() and shown.get("rev", -2) == revision and connected


func act(action: Dictionary) -> bool:
	return guest.act(action)


# --- people -----------------------------------------------------------------------------------------------

func _on_peers(players: Array) -> void:
	if players.is_empty():
		return                   # the link ended; _on_turn reports it
	var old := _players
	_players = players.duplicate(true)
	peers_changed.emit(_players, old)


func players() -> Array:
	return _players


func _on_error(reason: String) -> void:
	if guest.joined:
		rejected.emit(reason)
