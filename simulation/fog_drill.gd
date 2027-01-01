extends RefCounted

## One authority for local pass-and-play and network fog. Each seat gets
## its own contiguous revisions and observations, independent of transport.
const Rules := preload("res://simulation/match.gd")
const View := preload("res://simulation/seat_view.gd")
const Battle := preload("res://simulation/tank_battle.gd")

var _state: Rules
var _contacts: Array[Dictionary] = [{},{}]
var _revisions: Array[int] = [0,0]
var _updates: Array[Array] = [[],[]]
var _economies: Array[Dictionary] = [{},{}]
# Each unit has exactly one opposing observer. Assign an enemy-facing ID
# on first sight, independently of purchase order. Friendly IDs never change.
var _aliases: Dictionary[int,int] = {}
var _sources: Dictionary[int,int] = {}
# A stale contact struck by a blind shell stays stale. Only witnessed
# destruction may turn an enemy alias into a confirmed casualty.
var _confirmed: Dictionary[int,bool] = {}
var _observed_action := false
var _paused := false
var _fired_by := -1
var _signature := 0
# Preserve the original intended route or contact ID for deterministic replay.
var issued: Dictionary = {}

## Both the host and local pass-and-play opt into combat. Movement-only
## simulations remain available for independent detection tests.
func _init(settings: Dictionary = {}, combat: bool = false,picks: Array = [],armies: Array = [],first: int = 0,initial: Rules = null) -> void:
	var config := settings.duplicate(true)
	_state = initial if initial else (Battle.new(config,true,picks,armies,first) if combat else Rules.new(config,true,picks,armies,first))
	_observe(_state.units,_contacts)
	for seat in 2:
		for id: int in _contacts[seat]:
			_identify(id)
		_refresh_economy(seat)

func _identify(id: int) -> void:
	if _aliases.has(id):
		return
	var slots := _state.reserves
	for alias in slots.types.size():
		if slots.sides[alias]==slots.sides[id] and slots.types[alias]==slots.types[id] and not _sources.has(alias):
			_aliases[id] = alias
			_sources[alias] = id
			return

# Remap only accepted observations. A rejected route must never reserve IDs.
func _publish_ids(seat: int,events: Array) -> void:
	for event: Dictionary in events:
		if event.has("id") and _state.units[event.id].team!=seat:
			_identify(event.id)
			event.id = _aliases[event.id]

## Both seats see control. Payments and command phases remain private.
func _refresh_economy(seat: int) -> void:
	if _state.territory:
		_economies[seat] = _state.territory.summary(_state.units,_state.turn,seat)

## Seeing ground is necessary but insufficient. The target cell contributes
## concealment separately from intervening canopy. Neighbors always detect.
func _detects(observer: Dictionary,target: Dictionary,id: int) -> bool:
	var distance := Rules.distance(observer.pos,target.pos)
	if distance <= 1:
		return true
	var limit := _state.terrain.detection_limit(target.pos,_state.config.detection,observer.optics,target.stealth)
	if id==_fired_by:
		limit += _signature
	if distance > limit:
		return false
	var ray := _state.terrain.sightline(observer.pos,target.pos,int(observer.vision),not observer.vehicle,not target.vehicle)
	return ray.visible() and ray.cost <= limit

## Iterate pieces, not occupancy. A moving observer can share a friendly hex
## in transit. Each ledger contains only its own side's observations.
func _observe(pieces: Array[Dictionary],contacts: Array[Dictionary],updates: Array[Array] = []) -> void:
	var order: Array = []
	for i in pieces.size():
		if pieces[i].has("pos"):
			order.append(i)
	# A passenger is absent from both occupancy and observation. Retain
	# only a stale sighting until the observer clears its original hex.
	for seat in 2:
		for id: int in contacts[seat].keys():
			if pieces[id].has("pos"):
				continue
			var old: Dictionary = contacts[seat][id]
			if old.live and not updates.is_empty():
				updates[seat].append({"kind":"lost","id":id,"pos":old.pos})
			old.live = false
			for observer in pieces:
				if observer.team==seat and observer.has("pos") and Rules.distance(observer.pos,old.pos)<=1:
					contacts[seat].erase(id)
					break
	# Simultaneous contacts appear in map order, independent of hidden IDs.
	if _state.territory:
		order.sort_custom(func(a: int,b: int) -> bool: return pieces[a].pos < pieces[b].pos)
	for id: int in order:
		var target := pieces[id]
		var seat: int = 1-target.team
		var reports := contacts[seat]
		var previous: Dictionary = reports.get(id,{})
		var spotted := false
		var cleared := false
		for observer in pieces:
			if observer.team == target.team or not observer.has("pos"):
				continue
			if _detects(observer,target,id):
				spotted = true
				break
			if not previous.is_empty() and Rules.distance(observer.pos,previous.pos) <= 1:
				cleared = true
		if not updates.is_empty():
			var live: bool = previous.get("live",false)
			if spotted and not live:
				updates[seat].append({"kind":"spotted","id":id,"pos":target.pos})
			elif spotted and previous.pos != target.pos:
				updates[seat].append({"kind":"step","id":id,"pos":target.pos})
			elif live and not spotted:
				updates[seat].append({"kind":"lost","id":id,"pos":previous.pos})
		if spotted:
			reports[id] = {"pos":target.pos,"turn":_state.turn,"live":true}
		elif cleared:
			reports.erase(id)
		elif not previous.is_empty():
			previous.live = false

static func public_settings(source: Dictionary = {}) -> Dictionary:
	var settings := source.duplicate(true)
	if settings.is_empty():
		settings = Rules.fixture()
	for spec: Dictionary in settings.roster:
		spec.erase("offset")
	return settings

func damage_possible() -> bool:
	return (_state as Battle).damage_possible()

func conclude(reason: Rules.End) -> void:
	var battle := _state as Battle
	if not battle or battle.winner>=0:
		return
	battle.conclude(reason)
	for seat in 2:
		_updates[seat] = []
		_revisions[seat] += 1

func view() -> View:
	return _seat_board(null)

func _seat_board(landscape: Rules.Terrain) -> View:
	var board := View.new(public_settings(_state.config),false,[],[],0,landscape)
	if _state.sandbox:
		board.sandbox = true
		board.reserves.copy_test_slots(_state.reserves)
	board.seat = _state.team
	board.end_reason = _state.end_reason
	board.reserves.decks[board.seat] = _state.reserves.decks[board.seat].duplicate()
	board.load_contacts(snapshot(board.seat))
	for id: int in _state.recovery.jobs:
		if _state.units[id].team==board.seat:
			board.recovery.jobs[id] = _state.recovery.jobs[id].duplicate()
	for alias: int in _sources:
		if _state.reserves.sides[alias]!=board.seat:
			board.observed[_state.units[alias].code] = true
	return board

## Construct only permitted fields. A hidden contact never carries live HP,
## and only the owner receives MP or weapon readiness.
func snapshot(seat: int) -> Dictionary:
	if seat not in [0,1]:
		return {}
	var pieces: Array[Dictionary] = []
	var reports := _contacts[seat]
	var battle := _state as Battle
	for alias in _state.units.size():
		var own := _state.reserves.sides[alias]==seat
		if not own and not _sources.has(alias):
			pieces.append({})
			continue
		var id := alias if own else _sources[alias]
		var source := _state.units[id]
		var report: Dictionary = reports.get(id,{})
		var piece := {}
		if source.has("aboard") or source.has("lost_aboard"):
			if own:
				piece.hp = int(source.hp)
				if source.has("aboard"):
					piece.aboard = source.aboard
					if source.has("primary_ready"):
						piece.primary_ready = source.primary_ready
			elif not report.is_empty():
				piece = {"last":report.pos,"age":_state.turn-report.turn}
		elif not source.has("pos"):
			if source.has("hp") and (own or _confirmed.has(id)):
				piece.hp = 0
			elif not report.is_empty():
				piece = {"last":report.pos,"age":_state.turn-report.turn}
		elif source.team == seat:
			piece = {"pos":source.pos,"facing":source.facing,"left":source.left}
			if (battle or _state.sandbox) and source.has("primary_ready"):
				piece.primary_ready = source.primary_ready
		elif report.get("live",false):
			piece = {"pos":report.pos,"facing":source.facing}
		elif not report.is_empty():
			piece = {"last":report.pos,"age":_state.turn-report.turn}
		if (battle or _state.sandbox) and piece.has("pos"):
			piece.hp = int(source.hp)
		pieces.append(piece)
	var result := {"revision":_revisions[seat],"team":_state.team,"turn":_state.turn,
		"rules":_state.rules_revision(),"active":_state.active if seat==_state.team else -1,
		"paused":seat==_state.team and _paused,"units":pieces,"events":_updates[seat].duplicate(true)}
	if battle:
		result.winner = battle.winner
	if _state.territory:
		result.economy = _economies[seat].duplicate(true)
		if battle and battle.winner>=0:
			result.decks = _state.reserves.decks.duplicate(true)
	return result

## Require both a live report and current detection before the combat rules
## inspect the target. Unknown, lost and invented IDs get the same answer.
func _can_target(seat: int,id: int) -> bool:
	var report: Dictionary = _contacts[seat].get(id,{})
	if not report.get("live",false):
		return false
	var target := _state.units[id]
	if target.team==seat or target.get("pos")!=report.pos:
		return false
	for observer in _state.units:
		if observer.team==seat and observer.has("pos") and _detects(observer,target,id):
			return true
	return false

## One attack ends an activation, so only the most recent volley can still
## affect detection. Resolve damage first. Only survivors can spot the shot.
func _observe_attack(battle: Battle,updates: Array[Array]) -> void:
	var shot := battle.last_attack
	var victim: Dictionary = shot.changes[1]
	_fired_by = shot.changes[0].id
	_signature = shot.signature
	if shot.remaining==0:
		_confirmed[victim.id] = true
		_contacts[shot.team].erase(victim.id)
	# Report the observed impact only. The normal sight check below is the
	# sole source of enemy poses, even if the victim is destroyed.
	for batch in updates:
		batch.append(Battle.impact_report(shot))
	_observe(battle.units,_contacts,updates)
	if battle.winner<0:
		for batch in updates:
			batch.append({"kind":"turn"})
	_observed_action = false

## Resolve reports from the pre-shot contacts. Do not disclose a hit
## merely because a different victim was spotted in the same blast.
func _observe_shell(battle: Battle,updates: Array[Array],trail: Array[Vector2i],sky: Array[int]) -> void:
	var shot := battle.last_attack
	_fired_by = shot.changes[0].id
	_signature = shot.signature
	for seat in 2:
		var report := {"kind":"shell","turn":shot.turn,"pos":shot.pos,"hits":[],"trail":[]}
		for victim: Dictionary in shot.hits:
			var own: bool = battle.units[victim.id].team==seat
			if not own and not _contacts[seat].get(victim.id,{}).get("live",false):
				continue
			var disclosed := victim.duplicate()
			if not own:
				disclosed.id = _aliases[victim.id]
				if victim.remaining==0:
					_confirmed[victim.id] = true
					_contacts[seat].erase(victim.id)
			report.hits.append(disclosed)
		if seat==shot.team:
			report.trail = shot.trail.duplicate()
		else:
			report.trail = trail
			if not trail.is_empty():
				report.sky = sky
			if trail.is_empty() or trail.back()!=shot.pos:
				report.pos = Rules.NONE
		if report.pos!=Rules.NONE or not report.hits.is_empty() or not report.trail.is_empty() or battle.winner>=0:
			updates[seat].append(report)
	_observe(battle.units,_contacts,updates)
	var other := 1-int(shot.team)
	if _contacts[other].get(_fired_by,{}).get("live",false) and (updates[other].is_empty() or updates[other][0].kind!="shell"):
		updates[other].push_front({"kind":"shell","pos":Rules.NONE,"turn":shot.turn,"hits":[],"trail":[]})
	if updates[other].is_empty() and not _observed_action:
		updates[other].append({"kind":"hidden"})
	if battle.winner<0:
		for batch in updates:
			batch.append({"kind":"turn"})
	_observed_action = false

## Resolve only steps the mover actually takes. A contact during friendly
## transit stops the order on the next free hex. There is always one before
## a hidden blocker, since any adjacent stationary ally already detects it.
func _resolve_move(command: Dictionary,contacts: Array[Dictionary],updates: Array[Array]) -> int:
	var pieces := _state.units.duplicate(true)
	var route: Array = command.path
	var stop := false
	for step in range(route.size()):
		var dest: Vector2i = route[step]
		pieces[command.id].pos = dest
		updates[_state.team].append({"kind":"step","id":command.id,"pos":dest})
		_observe(pieces,contacts,updates)
		for report: Dictionary in contacts[_state.team].values():
			if report.live and route.find(report.pos,step+1) >= 0:
				stop = true
				break
		var occupant: int = _state.occupied.get(dest,-1)
		if stop and occupant in [-1,command.id]:
			return step+1
	return route.size()

func submit(command: Dictionary) -> String:
	var seat := _state.team
	var battle := _state as Battle
	if battle and battle.winner>=0:
		return "Battle finished"
	if not command.get("team") is int or command.team != seat:
		return "Stale order"
	if not command.get("revision") is int or command.revision != _revisions[seat]:
		return "Stale order"
	var accepted := command.duplicate()
	accepted.revision = _state.revision
	var error := _state.order_error(accepted)
	if error != "":
		return error
	var contacts: Array[Dictionary] = []
	var updates: Array[Array] = [[],[]]
	var paused := false
	if command.kind == "attack":
		if not battle:
			return "Unknown order"
		if not command.get("target") is int or not _sources.has(command.target) or not _can_target(seat,_sources[command.target]):
			return "Target unavailable"
		accepted.target = _sources[command.target]
	elif command.kind == "move":
		# Reject the entire visible plan before consulting any hidden pieces.
		# The transient preview stays inside the simulation. Reuse public
		# geography so replay never rebuilds an XL map for each step.
		var plan := _seat_board(_state.terrain).preview(command.id,command.path,command.reverse)
		if plan.error != "":
			return plan.error
		contacts = _contacts.duplicate(true)
		var steps := _resolve_move(command,contacts,updates)
		paused = steps < command.path.size()
		if paused:
			accepted.path = command.path.slice(0,steps)
	# Observe flight while all pre-impact observers are still alive.
	var trail: Array[Vector2i] = []
	var sky: Array[int] = []
	if command.kind=="shell" and battle and command.get("dest") is Vector2i and battle.cells.has(command.dest) \
			and battle.units[command.id].code=="SPG":
		var spotted: bool = _contacts[1-seat].get(command.id,{}).get("live",false)
		trail = Battle.Shell.path(battle,battle.units[command.id].pos,command.dest,1-seat,spotted,sky)
	var first_event := _state.events.size()
	error = _state.submit(accepted)
	if error != "":
		return error
	if paused or (command.kind=="attack" and command.target!=accepted.target):
		issued[_state.revision-1] = command.duplicate(true)
	var other := 1-seat
	if command.kind == "move":
		_contacts = contacts
	elif command.kind == "attack":
		_observe_attack(battle,updates)
	elif command.kind=="shell":
		_observe_shell(battle,updates,trail,sky)
	elif command.kind=="exit":
		# The passenger is now the only active unit. An enemy sees just a
		# normal sighting, or no revision at all if the squad is hidden.
		updates[seat].append({"kind":"exit","id":_state.active,"pos":command.dest})
		_observe(_state.units,_contacts,updates)
	elif command.kind in Rules.TRANSPORT:
		var action := _state.events[first_event]
		updates[seat].append({"kind":action.kind,"id":action.id,"pos":action.pos})
		_fired_by = -1
		_signature = 0
		_observe(_state.units,_contacts,updates)
		if not _observed_action and updates[other].is_empty():
			updates[other].append({"kind":"hidden"})
		for batch in updates:
			batch.append({"kind":"turn"})
		_observed_action = false
	elif command.kind in ["end","recover"]:
		_fired_by = -1
		_signature = 0
		_observe(_state.units,_contacts,updates)
		# A pass and a completely unobserved activation look identical.
		if not _observed_action:
			updates[other].append({"kind":"hidden"})
		updates[seat].append({"kind":"turn"})
		updates[other].append({"kind":"turn"})
		_observed_action = false
	elif command.kind == "purchase":
		var id := _state.active
		updates[seat].append({"kind":"purchased","id":id,"pos":_state.units[id].pos})
		_observe(_state.units,_contacts,updates)
	elif command.kind == "swap":
		for id: int in [command.id,command.ally]:
			updates[seat].append({"kind":"step","id":id,"pos":_state.units[id].pos})
		_observe(_state.units,_contacts,updates)
	else:
		var event := {"kind":"turned","id":command.id,"pos":_state.units[command.id].pos}
		updates[seat].append(event)
		if _contacts[other].get(command.id,{}).get("live",false):
			# Publishing the opponent's contact ID must leave the owner's ID intact.
			updates[other].append(event.duplicate())
	# Moving a stationed command can change public control with no sighting.
	# Send one marker per order, never one per step or hidden unit.
	if _state.territory and updates[other].is_empty() and _state.economy.control!=_economies[other].control:
		updates[other].append({"kind":"control"})
	if _state.team==seat and command.kind not in ["attack","shell"] and not updates[other].is_empty():
		_observed_action = true
	_paused = paused
	for player in range(2):
		if not updates[player].is_empty():
			_refresh_economy(player)
			_publish_ids(player,updates[player])
			_updates[player] = updates[player]
			_revisions[player] += 1
	return ""
