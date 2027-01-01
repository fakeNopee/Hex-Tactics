extends RefCounted

## In-memory account of one perspective. No file writes or network messages.
## Network input is the accepted planning view, even on the host. A shared
## screen has no private seat, so it never records either player's balance.
const RulesTuning := preload("res://simulation/tuning.gd")
const Rules := preload("res://simulation/match.gd")
const Battle := preload("res://simulation/tank_battle.gd")
const SeatView := preload("res://simulation/seat_view.gd")
const View := preload("res://network/drill_view.gd")
const FogView := preload("res://network/fog_view.gd")
const Metrics := preload("res://reports/performance.gd")
const SIDES := Rules.SIDE_NAMES
var _colors: Array[String] = []
const DIRECTIONS := ["E","SE","SW","W","NW","NE"]
var metrics := Metrics.new()
var rows: Array[Dictionary] = []
var seat := -1
var fog := false
var stopped := false
var test := false
var _meta: Dictionary
var _funds: Dictionary = {}
var _events_read := 0
# Only cargo disclosed to this perspective, indexed by map hex.
var _carried: Dictionary[Vector2i,String] = {}
var _turn: int
var _side: int
var _start: int
var _turn_start: int
var _end := -1
var _shot := ""
var _revision := -1
var _paused_at := -1

func pause() -> void:
	_paused_at = Time.get_ticks_msec()
	metrics.skip_frame()

func resume() -> void:
	if _paused_at>=0 and not stopped:
		var gap := Time.get_ticks_msec()-_paused_at
		_start += gap
		_turn_start += gap
		_paused_at = -1

func _init(board: Rules,now: int = Time.get_ticks_msec(),match_number: int = 0,restored: bool = false) -> void:
	_colors = [board.side_name(0),board.side_name(1)]
	if board is View:
		seat = board.seat
		fog = board is FogView
	else:
		fog = board is SeatView
	_start = now
	_turn_start = now
	_turn = board.turn
	_side = board.team
	_meta = {"format":1,"build":ProjectSettings.get_setting("application/config/version"),
		"rules":Battle.COMBAT_REVISION,"map":board.terrain.preset.name,
		"perspective":_colors[seat] if seat>=0 else "Shared","fog":fog,
		"first_side":_colors[_side],"outcome":"In progress"}
	test = restored or board.sandbox
	if board.sandbox:
		_meta.sandbox = true
	if test:
		_meta.test = true
		_meta.restored_turn = board.turn
	if match_number>0:
		_meta.match_number = match_number
	if fog:
		_meta.damage_scope = "Shared direct hits only" if _shared_fog() else "Confirmed hits only. Unseen enemy blast casualties are excluded."
	if not _shared_fog():
		# Map order, never slot or deployment order. Do not retain ID links.
		var cells := board.occupied.keys()
		cells.sort()
		for p: Vector2i in cells:
			var id: int = board.occupied[p]
			var unit := board.units[id]
			var opening := _piece(board,id,p,"spotted" if fog and unit.team!=seat else "deployed")
			opening.facing = DIRECTIONS[unit.facing]
			var rider := board.passenger(id)
			if rider>=0:
				_piece(board,rider,p,"deployed")
		_track_passengers(board)
		_finances(board,true)
	_events_read = board.events.size()
	_revision = board.revision
	_finish(board,now)

## Snapshot the public trial settings once. Later proposals and rewinds
## cannot change the run being reviewed, even if they reuse its turn.
func tuned(tuning: RulesTuning) -> void:
	if _meta.get("sandbox",false):
		_meta.merge(tuning.summary())

func _track_passengers(board: Rules) -> void:
	_carried.clear()
	for squad in board.units:
		if squad.has("aboard"):
			_carried[board.units[squad.aboard].pos] = squad.code

func _shared_fog() -> bool:
	return seat<0 and fog

func _piece(board: Rules,id: int,pos: Vector2i,kind: String) -> Dictionary:
	var unit := board.units[id]
	var row := {"turn":_turn,"side":_colors[unit.team],"event":kind,
		"unit":unit.code,"hex":board.label(pos)}
	rows.append(row)
	return row

func _finances(board: Rules,opening: bool = false) -> void:
	if seat<0 or board.economy.is_empty():
		return
	var current: int = board.economy.credits
	var owned := PackedStringArray()
	var zones := board.terrain.income.keys()
	for i in zones.size():
		if board.economy.control[i]==seat:
			owned.append(zones[i])
	var held := " / ".join(owned) if not owned.is_empty() else "None"
	if opening:
		_funds = {"opening_credits":current,"deployment_cost":int(board.terrain.preset.budget)-current,
			"credits":current,"income":0,"reinforcement_cost":0,"recovery_cost":0,"zones":held}
		if test:
			_funds.erase("deployment_cost")
	var payday := _turn!=board.turn and _side==seat
	var paid := board.recovery.spent if payday else 0
	var change: int = current+paid-_funds.credits
	_funds.recovery_cost += paid
	if opening or change!=0 or payday or _funds.zones!=held:
		var action := "opening" if opening else "income" if payday else "spending" if change<0 else "control"
		rows.append({"turn":_turn,"side":_colors[seat],"event":action,"credits":current+paid,
			"change":change,"zones":held})
	_funds.income += maxi(0,change)
	_funds.reinforcement_cost += maxi(0,-change)
	_funds.credits = current
	_funds.zones = held
	if not board.sandbox and (opening or change<0) and not _funds.has("first_exhausted"):
		for i in board.config.roster.size():
			var code: String = board.config.roster[i].code
			if code in board.reserves.decks[seat] and board.reserves.available(board.units,seat,i).is_empty():
				_funds.first_exhausted = "%s on turn %d" % [code,_turn]
				break

## Remember only our firing type until the corresponding acknowledgment.
## No path, request ID or rejected order belongs in the record.
func submitted(board: Rules,order: Dictionary) -> void:
	_shot = ""
	if order.kind in ["attack","shell"] and not _shared_fog() and (seat<0 or board.team==seat):
		_shot = board.units[order.id].code
	# In pass-and-play fog even the total order count would leak unseen moves.
	if not _shared_fog():
		metrics.begin_order()

func rejected() -> void:
	_shot = ""
	metrics.cancel_order()

func _hit(board: Rules,hit: Dictionary,source: String) -> void:
	var row := _piece(board,hit.id,hit.pos,"hit")
	row.before = int(hit.before)
	row.remaining = int(hit.remaining)
	if row.side==_colors[_side]:
		row.event = "friendly fire"
	if source!="" and (seat<0 or seat==_side):
		row.shooter = source
	if hit.remaining==0 and _carried.has(hit.pos):
		rows.append({"turn":_turn,"side":row.side,"event":"friendly cargo loss" if row.event=="friendly fire" else "lost aboard","unit":_carried[hit.pos],
			"hex":row.hex,"shooter":row.get("shooter","")})

func _event(board: Rules,event: Dictionary) -> void:
	match event.kind:
		"turn","turn_started": pass # Record once from the accepted turn change.
		"shell":
			var row := {"turn":_turn,"side":_colors[_side],"event":"shell"}
			if event.pos!=Rules.NONE:
				row.hex = board.label(event.pos)
			if not fog or seat==_side:
				row.unit = "SPG"
			rows.append(row)
			for victim: Dictionary in event.hits:
				_hit(board,victim,"SPG")
		"hit": _hit(board,event,_shot)
		"attack": _hit(board,Battle.impact_report(event),_shot)
		"hidden": rows.append({"turn":_turn,"side":_colors[_side],"event":"hidden"})
		"board","unload","exit":
			_piece(board,event.id,event.pos,event.kind)
		"spotted","lost","step","turned","purchased","swapped":
			if event.kind=="purchased":
				var arrival: Dictionary = event.changes[0] if event.has("changes") else event
				var rider := board.passenger(arrival.id)
				if rider>=0:
					_piece(board,rider,arrival.pos,"purchased")
			if event.has("changes"):
				for change: Dictionary in event.changes:
					var row := _piece(board,change.id,change.pos,event.kind)
					if event.kind=="turned":
						row.facing = DIRECTIONS[change.facing]
			else:
				var row := _piece(board,event.id,event.pos,event.kind)
				if event.kind=="turned" and board.units[event.id].has("facing"):
					row.facing = DIRECTIONS[board.units[event.id].facing]

func _close_turn(now: int) -> void:
	rows.append({"turn":_turn,"side":_colors[_side],"event":"turn end",
		"seconds":floori((now-_turn_start)/1000.0)})
	_turn_start = now

func _finish(board: Rules,now: int) -> void:
	if board.winner<0:
		return
	_meta.outcome = "Draw" if board.winner==Rules.Deck.DRAW else _colors[board.winner]+" wins"
	_meta.reason = "Command-only decks" if board.winner==Rules.Deck.DRAW else "Last command destroyed"
	if board.winner==Rules.Deck.DRAW and board.revision>0:
		_meta.reason = "Both last commands destroyed"
	if board.end_reason!=Rules.End.NONE:
		_meta.reason = board.end_text()
	elif not _shared_fog() and board.revision>0:
		# The result screen already identifies a decisive shell. No hidden
		# victim, position or damage is inferred from that outcome.
		var impact: Dictionary = board.impact if board is SeatView else board.last_attack
		if impact.get("kind")=="shell":
			_meta.reason += " by artillery"
	_close_turn(now)
	stop(now)

func stop(now: int = Time.get_ticks_msec()) -> void:
	if stopped:
		return
	stopped = true
	_end = now
	if not _meta.has("reason"):
		_meta.outcome = "Interrupted"
	rejected()
	metrics.sampling = false

## Called once per accepted result. Local fog replaces its board at handoff
## and has independent revision counters. Only impacts and turns are common.
func accepted(board: Rules,now: int = Time.get_ticks_msec()) -> void:
	if stopped or (not _shared_fog() and board.revision<=_revision):
		return
	_revision = board.revision
	if board.end_reason!=Rules.End.NONE:
		_finish(board,now)
		return
	if _side==seat or seat<0:
		metrics.accept_order()
	if _shared_fog():
		if board.impact.get("kind")=="hit" and board.impact.turn==_turn:
			_hit(board,board.impact,"")
	else:
		for i in range(_events_read,board.events.size()):
			_event(board,board.events[i])
		_events_read = board.events.size()
		_track_passengers(board)
		_finances(board)
		for id: int in board.recovery.payments:
			var payment: Dictionary = board.recovery.payments[id]
			var row := _piece(board,id,board.units[id].pos,"recovery")
			row.before = payment.before
			row.remaining = payment.remaining
			if seat>=0:
				row.change = -payment.cost
	_shot = ""
	if board.turn!=_turn:
		_close_turn(now)
		_turn = board.turn
		_side = board.team
	_finish(board,now)

## Derive totals only on request. The snapshot owns every nested value so a
## pending preview cannot change beneath the player when new packets arrive.
func snapshot(now: int = Time.get_ticks_msec()) -> Dictionary:
	var info := _meta.duplicate()
	info.turn = _turn
	info.seconds = floori(((_end if stopped else now)-_start)/1000.0)
	var sides := {}
	var types := {}
	for side: String in SIDES:
		sides[side] = {"damage":0,"taken":0,"kills":0,"losses":0,"command_kills":0}
		if not _shared_fog():
			sides[side].steps = 0
	for row in rows:
		if not row.has("unit"):
			continue
		var side: String = row.side
		var other: String = SIDES[1-SIDES.find(side)]
		var stats := _type(types,side,row.unit)
		match row.event:
			"spotted","deployed":
				if seat>=0 and side!=_colors[seat] and not info.has("first_contact"):
					info.first_contact = row.turn
				if row.event=="deployed":
					stats.deployed += 1
			"step","swapped":
				stats.steps += 1
				sides[side].steps += 1
			"purchased":
				stats.arrivals += 1
				if seat>=0 and side==_colors[seat] and not info.has("first_purchase"):
					info.first_purchase = row.turn
			"shell":
				# Full visibility includes the opposing shell in the timeline.
				# Per-weapon statistics are tracked only for the local seat.
				if stats.has("shots"):
					stats.shots += 1
					stats.hp_per_volley = snappedf(float(stats.damage)/stats.shots,0.01)
			"friendly fire":
				var amount: int = row.before-row.remaining
				var kill := int(row.remaining==0)
				if not info.has("first_hit"):
					info.first_hit = row.turn
				sides[side].taken += amount
				sides[side].losses += kill
				stats.taken += amount
				stats.losses += kill
			"friendly cargo loss":
				info.transport_losses = int(info.get("transport_losses",0))+1
				sides[side].losses += 1
				stats.losses += 1
			"lost aboard":
				info.transport_losses = int(info.get("transport_losses",0))+1
				sides[side].losses += 1
				sides[other].kills += 1
				stats.losses += 1
				if row.shooter!="":
					_type(types,other,row.shooter).kills += 1
			"hit":
				var amount: int = row.before-row.remaining
				var kill := int(row.remaining==0)
				if not info.has("first_hit"):
					info.first_hit = row.turn
				sides[side].taken += amount
				sides[side].losses += kill
				sides[other].damage += amount
				sides[other].kills += kill
				if row.unit=="CMD":
					sides[other].command_kills += kill
				stats.taken += amount
				stats.losses += kill
				if row.has("shooter"):
					var shooter := _type(types,other,row.shooter)
					shooter.damage += amount
					shooter.kills += kill
					if row.unit=="CMD":
						shooter.command_kills += kill
					if row.shooter!="SPG":
						shooter.shots += 1
					shooter.hp_per_volley = snappedf(float(shooter.damage)/shooter.shots,0.01)
	return {"match":info,"sides":sides,"units":types.values(),"economy":_funds.duplicate(),
		"events":rows.duplicate(true),"metrics":metrics.summary()}

func _type(types: Dictionary,side: String,code: String) -> Dictionary:
	var key := side+" "+code
	if not types.has(key):
		var stats := {"side":side,"unit":code,"taken":0,"losses":0}
		if not _shared_fog():
			stats.steps = 0
		if not _shared_fog() and (seat<0 or side==_colors[seat]):
			stats.merge({"deployed":0,"arrivals":0,"shots":0,"damage":0,"kills":0,"command_kills":0})
		elif not fog:
			stats.merge({"deployed":0,"arrivals":0})
		types[key] = stats
	return types[key]
