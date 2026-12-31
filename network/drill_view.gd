extends "res://simulation/seat_view.gd"

## Only static definitions and the local seat's permitted results feed previews.
const Host := preload("res://simulation/drill_host.gd")
const Gun := Host.Battle.Gun
const Plan := preload("res://simulation/deployment.gd")
var opening: Plan
var first_side := 0
var last_request := 0
var pending_order: Dictionary = {}
# All damage in this drill is direct and witnessed by both participants.
# Track confirmed HP across lost sightings without restoring hidden poses.
var _health: Array[int] = []
var _identified: Dictionary[int,bool] = {}

func _init(player: int,settings: Dictionary = {}) -> void:
	super(Host.settings() if settings.is_empty() else settings,false)
	seat = player
	reserves.decks[seat] = Deck.starter(config.roster)
	revision = -1
	for index in reserves.types:
		_health.append(int(config.roster[index].hp))

func _side(id: int) -> int:
	return reserves.sides[id]

func _allowed_position(id: int,p: Vector2i) -> bool:
	return cells.has(p) and terrain.entry_error(p,config.roster[reserves.types[id]].mobility)==""

func _allowed_step(id: int,a: Vector2i,b: Vector2i) -> bool:
	return distance(a,b)==1 and terrain.crossing_error(a,b,config.roster[reserves.types[id]].mobility)==""

func rules_revision() -> int:
	return Host.Battle.COMBAT_REVISION

## The impact report has no source. A single living shooter must explain
## every observed change. Never derive an origin from a stale sighting.
func _matches_shooter(id: int,result: Dictionary,hit: Dictionary) -> bool:
	var old := units[id]
	if (_side(id)==seat or not result.has("paused")) and not old.has("pos"):
		return false
	if _health[id]==0 or active not in [-1,id] or not Gun.armed(old.code):
		return false
	var current: Dictionary = result.units[id]
	if team==seat:
		if pending_order.get("kind")!="attack" or pending_order.get("id")!=id or pending_order.get("target")!=hit.id:
			return false
		var shot := Gun.new(self,id).inspect(hit.pos)
		return shot!=null and shot.volley!=null and shot.volley.select_order(pending_order) \
			and shot.volley.remaining==hit.remaining and current.get("facing")==shot.volley.fire_facing
	var origin: Vector2i = old.get("pos",current.get("pos",NONE))
	if origin==NONE:
		return hit.before-hit.remaining<=Gun.Volley.damage_cap(config,old.code,units[hit.id])
	if origin==hit.pos:
		return false
	var facing: int = old.get("facing",current.get("facing",0))
	var forecast := Gun.Volley.new(config,terrain,origin,facing,hit.pos,units[hit.id],false,old.code)
	return (not current.has("pos") or current.facing==forecast.fire_facing) and forecast.can_leave(hit.remaining)

func _valid_hit(result: Dictionary,hit: Dictionary) -> bool:
	if revision<0 or hit.get("kind")!="hit" or hit.get("turn")!=turn or result.active!=-1 \
			or not hit.get("id") is int or not hit.get("before") is int or not hit.get("remaining") is int:
		return false
	var target: int = hit.id
	if target<0 or target>=units.size() or _side(target)==team or not units[target].has("pos") \
			or not hit.get("pos") is Vector2i or units[target].pos!=hit.pos or hit.before!=_health[target] \
			or hit.remaining<0 or hit.remaining>=hit.before:
		return false
	var terminal: bool = result.winner!=-1
	if result.turn!=turn+int(not terminal) or result.team!=(team if terminal else 1-team):
		return false
	if hit.remaining==0 and units[target].code=="CMD":
		# The owner and full boards can count surviving commands. A fog
		# attacker cannot rule out a previously unseen purchase.
		var uncertain := result.has("paused") and team==seat
		var survivor := false
		var possible := false
		for id: int in reserves.commands[1-team]:
			if id==target or _health[id]==0:
				continue
			if units[id].has("pos") or _identified.has(id):
				survivor = true
			elif uncertain:
				possible = true
		if terminal and (survivor or result.winner!=team):
			return false
		if not terminal and not survivor and not possible:
			return false
	elif terminal:
		return false
	var required := -1
	for id in range(units.size()):
		var old := units[id]
		var current: Dictionary = result.units[id]
		if not current.has("pos"):
			continue
		if old.has("pos") and old.pos!=current.pos:
			return false
		# Only the shooter can turn or become newly visible on a shot.
		if old.get("facing")!=current.facing:
			if _side(id)!=team or required!=-1:
				return false
			required = id
	for id in range(units.size()):
		if _side(id)==team and required in [-1,id] and _matches_shooter(id,result,hit):
			return true
	return false

## Shared by both modes. The only legal health change is the reported
## victim's. Reload clocks change only when the owner fires a cannon or missile.
func _valid_combat(result: Dictionary,hit: Dictionary) -> bool:
	if winner>=0 or not result.get("winner") is int or not _valid_arrivals(result):
		return false
	var disclose: bool = result.winner>=0 and not terrain.income.is_empty()
	if disclose!=result.has("decks"):
		return false
	if disclose:
		if not result.decks is Array or not Deck.valid_pair(config.roster,result.decks) or result.decks[seat]!=reserves.decks[seat]:
			return false
		var counts := {}
		for id in result.units.size():
			var item: Dictionary = result.units[id]
			if _side(id)==seat:
				continue
			var spec: Dictionary = config.roster[reserves.types[id]]
			if not _identified.has(id) and not item.has("hp") and not item.has("last"):
				continue
			counts[spec.code] = counts.get(spec.code,0)+1
			if counts[spec.code]>result.decks[1-seat].count(spec.code)*int(spec.copies):
				return false
	if hit.is_empty():
		if result.winner==Deck.DRAW:
			if not disclose or revision>=0 or not Deck.unarmed(result.decks[0]) or not Deck.unarmed(result.decks[1]):
				return false
		elif result.winner!=-1 or pending_order.get("kind")=="attack":
			return false
	elif not _valid_hit(result,hit):
		return false
	for id in range(_health.size()):
		var item: Dictionary = result.units[id]
		var hp: int = hit.remaining if hit.get("id")==id else _health[id]
		if hp==0:
			if item.get("hp")!=0 or item.has("pos"):
				return false
			continue
		if not item.has("pos"):
			if item.has("hp"):
				return false
			continue
		if not item.get("hp") is int or item.hp!=hp:
			return false
		var ready: int = units[id].get("primary_ready",0) if revision>=0 else 0
		if not hit.is_empty() and team==seat and id==pending_order.id \
				and (pending_order.get("ammo","")!="" or pending_order.get("missile",false)):
			ready = Gun.next_primary_turn(self,units[id].code)
		if ready==0:
			if item.has("primary_ready"):
				return false
		elif not item.get("primary_ready") is int or item.primary_ready!=ready:
			return false
	return true

func _accept_combat(result: Dictionary,hit: Dictionary) -> void:
	opening = null
	if result.has("decks"):
		reserves.decks[1-seat] = result.decks[1-seat].duplicate()
	for id in result.units.size():
		if result.units[id].has("pos") or result.units[id].has("last"):
			_identified[id] = true
	for event: Dictionary in result.events:
		if event.kind=="spotted":
			_identified[event.id] = true
	for id: int in _identified:
		if _side(id)!=seat:
			observed[config.roster[reserves.types[id]].code] = true
	winner = result.winner
	impact = hit.duplicate()
	if not hit.is_empty():
		_health[hit.id] = hit.remaining
	pending_order.clear()

func _valid_piece(item: Variant, snapshot: bool) -> bool:
	if not item is Dictionary or not item.get("id") is int:
		return false
	var id: int = item.id
	if id < 0 or id >= reserves.types.size():
		return false
	var owner := _side(id)
	var spec: Dictionary = config.roster[reserves.types[id]]
	if snapshot and (not item.get("team") is int or item.team != owner or not item.get("code") is String or item.code != spec.code):
		return false
	if snapshot and not item.has("hp"):
		return item.size()==3
	if snapshot and item.get("hp")==0:
		return item.size()==4 and item.hp is int
	if not item.get("pos") is Vector2i or not _allowed_position(id,item.pos):
		return false
	if not item.get("facing") is int or item.facing < 0 or item.facing > 5:
		return false
	if owner == seat and (not item.get("left") is int or item.left < 0 or item.left > spec.mp):
		return false
	return item.size()==3+int(owner==seat)+(3+int(item.has("primary_ready")) if snapshot else 0)

func _valid_event(event: Variant, view: Dictionary) -> bool:
	if not event is Dictionary or event.size() != 6 or not event.get("changes") is Array:
		return false
	for key: String in ["revision","turn","team","rules"]:
		if not event.get(key) is int or event[key] != view[key]:
			return false
	if not event.get("kind") is String:
		return false
	var living := 0
	for u: Dictionary in view.units:
		if u.team==view.team and u.has("pos"):
			living += 1
	var sizes := {"purchased":1,"step":1,"turned":1,"swapped":2,"turn_started":living}
	if event.changes.size() != sizes.get(event.kind,-1):
		return false
	for change: Variant in event.changes:
		if not _valid_piece(change,false) or not view.units[change.id].has("pos"):
			return false
	return true

## A revision describes one action. Its final changes must agree with the
## filtered board, including private balances only where this seat sees them.
func _consistent_result(view: Dictionary) -> bool:
	if view.revision == 0:
		return view.turn == 1 and view.team == first_side and view.active == -1
	var kind: String = view.events[0].kind
	var passed := kind == "turn_started"
	if view.turn != turn+int(passed) or view.team != (1-team if passed else team):
		return false
	if passed:
		if view.active != -1:
			return false
	elif view.active < 0 or (active >= 0 and view.active != active):
		return false
	if view.events.size() > 1 and kind != "step":
		return false
	var final := {}
	for event: Dictionary in view.events:
		if event.kind != kind or (not passed and event.changes[0].id != view.active):
			return false
		for change: Dictionary in event.changes:
			if view.units[change.id].team != view.team or (kind != "step" and final.has(change.id)):
				return false
			if kind in ["step","swapped"]:
				var source: Dictionary = final.get(change.id,units[change.id])
				if not source.has("pos") or not _allowed_step(change.id,source.pos,change.pos):
					return false
			final[change.id] = change
	for item: Dictionary in view.units:
		if not item.has("pos"):
			continue
		if passed:
			var old := units[item.id]
			if item.pos!=old.get("pos") or item.facing!=old.get("facing"):
				return false
			if item.team==seat and item.left!=(int(old.mp) if view.team==seat else old.left):
				return false
		var expected: Dictionary = final.get(item.id,units[item.id])
		if not expected.has("pos") or item.pos != expected.pos or item.facing != expected.facing or item.get("left") != expected.get("left"):
			return false
	return true

func _hit_balances(view: Dictionary) -> bool:
	for id in range(units.size()):
		var item: Dictionary = view.units[id]
		if not item.has("pos"):
			continue
		var old := units[id]
		if item.team==seat and item.left!=(int(old.mp) if view.team==seat and view.winner<0 else old.left):
			return false
	return true

## Verify our exact locked formation. A full board may also check public
## deployment restrictions on the opponent, without knowing their cards.
func _valid_opening(result: Dictionary,fog: bool) -> bool:
	if not opening.ready or result.team!=first_side or result.last_request!=0:
		return false
	var enemy_budget := int(terrain.preset.budget)
	var enemy_home := false
	for id in result.units.size():
		var item: Dictionary = result.units[id]
		var own := _side(id)==seat
		if own and item.has("pos")!=opening.formation.has(id):
			return false
		if not item.has("pos"):
			if item.has("hp") or item.has("last"):
				return false
			continue
		var cell: Terrain.Cell = cells[item.pos]
		var spec: Dictionary = config.roster[reserves.types[id]]
		if cell.deployment!=_side(id):
			return false
		if own:
			var expected: Dictionary = opening.formation[id]
			if item.pos!=expected.pos or item.facing!=expected.facing or item.left!=spec.mp:
				return false
		else:
			if fog:
				# The two painted areas on Three Crossings are farther apart
				# than the maximum detection range.
				return false
			enemy_budget -= int(spec.price)
			if spec.code=="CMD" and cell.zone==terrain.homes[1-seat]:
				enemy_home = true
	return fog or (enemy_home and enemy_budget>=0)

## Only an accepted purchase may populate a new friendly or fully
## visible slot. Unseen enemy appearances use the ordinary sight reports.
func _valid_arrivals(result: Dictionary) -> bool:
	var fog := result.has("paused")
	var buying: bool = not result.events.is_empty() and result.events[0] is Dictionary and result.events[0].get("kind")=="purchased"
	if buying and (revision<0 or active!=-1 or result.active<0 or result.active>=units.size() \
			or _side(result.active)!=team or (fog and team!=seat)):
		return false
	if team==seat and buying!=(pending_order.get("kind")=="purchase"):
		return false
	if revision<0 and opening:
		return _valid_opening(result,fog)
	for id in result.units.size():
		var own := _side(id)==seat
		if fog and not own:
			if revision<0 and id>=reserves.opening and not result.units[id].is_empty():
				return false
			continue
		var item: Dictionary = result.units[id]
		var present := item.has("pos") or item.has("hp")
		if revision<0:
			if present!=item.has("pos") or (present and id>=reserves.opening):
				return false
			if own and present!=reserves.deployed(id):
				return false
			if id<reserves.opening and (terrain.income.is_empty() or config.roster[reserves.types[id]].code=="CMD") and not present:
				return false
			continue
		var before: bool = units[id].has("pos") or units[id].has("hp")
		if not buying or id!=result.active:
			if before!=present:
				return false
			continue
		if before or not item.has("pos"):
			return false
		var index := reserves.types[id]
		var spawn := terrain.spawns.find(item.pos)
		var available := reserves.available(units,team,index) if own else reserves.unused(units,team,index)
		if spawn<0 or item.facing!=spawn*3 or occupied.has(item.pos) or available.is_empty() or available[0]!=id:
			return false
		if economy.control[terrain.income.keys().find(terrain.homes[spawn])]!=team:
			return false
		if own and (pending_order.get("index")!=index or pending_order.get("spawn")!=spawn \
				or item.left!=config.roster[index].mp or purchase_error(index,spawn)!=""):
			return false
	return true

func _command_phase(result: Dictionary,id: int,zone: String,fog: bool,previous: int) -> int:
	if zone=="":
		return Territory.Phase.OUTSIDE
	if revision<0:
		return Territory.Phase.STATIONED if zone==terrain.homes[seat] else Territory.Phase.WAITING
	if team==seat:
		for event: Dictionary in result.events:
			if event.kind not in ["step","swapped","purchased"]:
				continue
			if fog:
				if event.id==id:
					return Territory.Phase.MOVED
			else:
				for change: Dictionary in event.changes:
					if change.id==id:
						return Territory.Phase.MOVED
		if result.turn>turn:
			return Territory.Phase.WAITING if previous==Territory.Phase.MOVED else Territory.Phase.STATIONED
	return previous

func _valid_economy(result: Dictionary,fog: bool) -> bool:
	if terrain.income.is_empty():
		return not result.has("economy")
	if not result.get("economy") is Dictionary:
		return false
	var data: Dictionary = result.economy
	var zones := terrain.income.keys()
	var commands: Array = reserves.commands[seat]
	if data.size()!=3 or not data.get("credits") is int or not data.get("phases") is Array \
			or data.phases.size()!=commands.size() or not data.get("control") is Array or data.control.size()!=zones.size():
		return false
	var stationed := {}
	for i in commands.size():
		var id: int = commands[i]
		var own: Dictionary = result.units[id]
		var zone := terrain.cells[own.pos].zone if own.has("pos") else ""
		var previous: int = economy.phases[i] if revision>=0 else Territory.Phase.OUTSIDE
		if not data.phases[i] is int or data.phases[i]!=_command_phase(result,id,zone,fog,previous):
			return false
		if data.phases[i]==Territory.Phase.STATIONED:
			stationed[zone] = stationed.get(zone,0)+1
	var seen := {}
	var hidden := 0
	for id: int in reserves.commands[1-seat]:
		var other: Dictionary = result.units[id]
		if other.has("pos"):
			var zone := terrain.cells[other.pos].zone
			seen[zone] = seen.get(zone,0)+1
		elif fog and (other.is_empty() or other.has("last")):
			hidden += 1
	for i in zones.size():
		var owner: Variant = data.control[i]
		var contributors: int = stationed.get(zones[i],0)
		var visible: int = seen.get(zones[i],0)
		if not owner is int or owner not in [seat,1-seat,Territory.Owner.CONTESTED,
				Territory.Owner.UNKNOWN if fog else Territory.Owner.NEUTRAL]:
			return false
		if owner==seat or owner==Territory.Owner.CONTESTED:
			if contributors==0:
				return false
		if owner==1-seat and visible==0:
			return false
		if owner==Territory.Owner.CONTESTED:
			hidden -= maxi(0,contributors-visible)
		elif owner==1-seat:
			hidden -= maxi(0,contributors+1-visible)
		elif owner!=seat and contributors>0:
			# A hidden majority can outnumber one of our stationed commands.
			hidden -= contributors+1
		if hidden<0:
			return false
	var expected: int
	if revision<0:
		expected = opening.credits if opening else Territory.opening(terrain,config.roster,reserves.decks[seat])
	else:
		expected = economy.credits
	if revision>=0 and team==seat:
		if result.turn==turn+1:
			expected += Territory.income(terrain,data.control,seat)
		elif pending_order.get("kind")=="purchase":
			expected -= int(config.roster[pending_order.index].price)
	return data.credits==expected

## Require revision zero first, then one complete result per reliable packet.
## Validate into temporary collections before replacing the current board.
func apply_snapshot(view: Dictionary, expected_request: int) -> bool:
	if view.size()!=9+int(view.has("economy"))+int(view.has("decks")) or not view.get("units") is Array or not view.get("events") is Array:
		return false
	for key: String in ["revision","rules","turn","team","active","last_request"]:
		if not view.get(key) is int:
			return false
	if view.revision != revision+1 or view.rules != Host.Battle.COMBAT_REVISION or view.last_request != expected_request \
			or expected_request!=last_request+int(revision>=0 and team==seat):
		return false
	if view.team not in [0,1] or view.turn < 1 or view.active < -1:
		return false
	if view.units.size() != reserves.types.size() or view.events.is_empty() != (view.revision == 0):
		return false
	var pieces: Array[Dictionary] = []
	var positions := {}
	for item: Variant in view.units:
		if not _valid_piece(item,true) or item.id != pieces.size():
			return false
		if not item.has("pos"):
			pieces.append(item.duplicate())
			continue
		if positions.has(item.pos):
			return false
		var piece: Dictionary = config.roster[reserves.types[item.id]].duplicate(true)
		piece.merge(item,true)
		pieces.append(piece)
		positions[item.pos] = item.id
	if view.active >= pieces.size() or (view.active >= 0 and (pieces[view.active].team != view.team or not pieces[view.active].has("pos"))):
		return false
	var hit := {}
	for event: Variant in view.events:
		if event is Dictionary and event.get("kind")=="hit":
			if view.events.size()!=1 or event.size()!=9 or event.get("revision")!=view.revision \
					or event.get("team")!=team or event.get("rules")!=view.rules:
				return false
			hit = event
		elif not _valid_event(event,view):
			return false
	if not _valid_combat(view,hit) or not (_consistent_result(view) if hit.is_empty() else _hit_balances(view)):
		return false
	if not _valid_economy(view,false):
		return false
	_accept_combat(view,hit)
	economy = view.get("economy",{}).duplicate(true)
	units = pieces
	occupied = positions
	revision = view.revision
	team = view.team
	turn = view.turn
	active = view.active
	last_request = expected_request
	events.append_array(view.events.duplicate(true))
	return true
