extends "res://simulation/seat_view.gd"

## Only static definitions and the local seat's permitted results feed previews.
const MatchClock := preload("res://simulation/match_clock.gd")
const Host := preload("res://simulation/drill_host.gd")
const Gun := Host.Battle.Gun
const Shell := Gun.Shell
const Plan := preload("res://simulation/deployment.gd")
var opening: Plan
var first_side := 0
var last_request := 0
var pending_order: Dictionary = {}
# Blind hits and recovery can change a lost contact's health in either
# direction. Keep confirmed casualties final across all future sightings.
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
	if _health[id]==0 or active not in [-1,id] or not Gun.armed(old.code) or old.code=="SPG":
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
	if not sandbox and hit.remaining==0 and units[target].code=="CMD":
		# The owner and full boards can count surviving commands. A fog
		# attacker cannot rule out a previously unseen purchase.
		var uncertain := result.has("paused") and team==seat
		var survivor := false
		var possible := false
		for id: int in reserves.commands[1-team]:
			if id==target or _health[id]==0:
				continue
			if units[id].has("pos") or (not uncertain and _identified.has(id)):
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

static func _after_hit(shot: Dictionary,id: int,before: int) -> int:
	if shot.get("id")==id:
		return shot.remaining
	for victim: Dictionary in shot.get("hits",[]):
		if victim.id==id:
			return victim.remaining
	return before

static func _killed(shot: Dictionary,id: int) -> bool:
	return _after_hit(shot,id,1)==0

## The shooter knows the exact target. A defender under fog may receive
## just part of the evidence. Never require a guessed launch position.
func _valid_shell(result: Dictionary,shot: Dictionary) -> bool:
	if revision<0 or shot.size()!=5+int(shot.has("sky")) or not shot.get("turn") is int or shot.turn!=turn \
			or not shot.get("pos") is Vector2i or not shot.get("hits") is Array or not shot.get("trail") is Array \
			or shot.hits.size()>Shell.MAX_HITS or shot.trail.size()>Shell.MAX_TRAIL or result.active!=-1 \
			or result.winner not in [-1,0,1,Deck.DRAW] or result.turn!=turn+int(result.winner<0) \
			or result.team!=(1-team if result.winner<0 else team):
		return false
	var fog := result.has("paused")
	var incoming := fog and team!=seat
	var known: bool = shot.pos!=NONE
	if (known and not cells.has(shot.pos)) or (not known and not incoming):
		return false
	var victims := {}
	for hit: Variant in shot.hits:
		if not hit is Dictionary or hit.size()!=4 or not hit.get("id") is int or hit.id<0 or hit.id>=units.size() \
				or victims.has(hit.id) or not hit.get("pos") is Vector2i or not units[hit.id].has("pos") \
				or hit.pos!=units[hit.id].pos or not hit.get("before") is int or hit.before!=_health[hit.id] \
				or not hit.get("remaining") is int or hit.remaining<0 or hit.remaining>=hit.before:
			return false
		victims[hit.id] = true
	if known:
		if shot.hits!=Shell.hits(self,shot.pos):
			return false
	elif not shot.hits.is_empty():
		# There must be a single possible blast explaining every visible loss.
		var possible := false
		for p: Vector2i in cells:
			if distance(shot.hits[0].pos,p)<=Shell.MAX_RADIUS and Shell.hits(self,p)==shot.hits:
				possible = true
				break
		if not possible:
			return false
	if shot.has("sky")!=(incoming and not shot.trail.is_empty()) or (shot.has("sky") and \
			(not shot.sky is Array or shot.sky.size()!=shot.trail.size())):
		return false
	var seen := {}
	for i in shot.trail.size():
		var p: Variant = shot.trail[i]
		if not p is Vector2i or not cells.has(p) or seen.has(p):
			return false
		if incoming:
			if not shot.sky[i] is int:
				return false
			var sample: int = shot.sky[i]
			var band := sample&~Shell.BREAK
			if band<0 or band>Shell.MAX_BAND or (band==0)!=(p==shot.pos):
				return false
			if sample&Shell.BREAK:
				if i==0:
					return false
			elif i>0 and distance(p,shot.trail[i-1])!=1:
				return false
			# Test the highest point in the disclosed band. Exact heights
			# would let a defender reconstruct the hidden ends of the arc.
			if not Shell.observed(self,seat,p,-1 if band==0 else band*Shell.BAND*100):
				return false
		seen[p] = true
	if incoming and known and (shot.trail.is_empty() or shot.trail.back()!=shot.pos):
		return false
	var shooter := -1
	if not incoming:
		if shot.trail.is_empty() or shot.trail!=Shell.path(self,shot.trail[0],shot.pos):
			return false
		shooter = occupied.get(shot.trail[0],-1)
		if shooter<0 or units[shooter].code!="SPG" or _side(shooter)!=team or active not in [-1,shooter]:
			return false
		if team==seat and (pending_order.get("kind")!="shell" or pending_order.get("id")!=shooter \
				or pending_order.get("dest")!=shot.pos or units[shooter].get("primary_ready",0)>turn):
			return false
	var changed := -1
	for id in units.size():
		var old := units[id]
		var item: Dictionary = result.units[id]
		if not item.has("pos"):
			if old.has("pos") and not _killed(shot,id) and (not fog or _side(id)==seat):
				return false
			continue
		if old.get("pos",item.pos)!=item.pos:
			return false
		if old.get("facing")!=item.facing:
			if changed!=-1 or _side(id)!=team or old.code!="SPG" or (not incoming and id!=shooter):
				return false
			changed = id
	if incoming:
		shooter = changed
	if known and shooter>=0:
		var gun: Dictionary = result.units[shooter]
		if not gun.has("pos"):
			return false
		var d := distance(gun.pos,shot.pos)
		if d<config.howitzer.min_range or d>config.howitzer.max_range \
				or gun.facing!=Gun.Volley.firing_direction(shot.pos-gun.pos,units[shooter].get("facing",gun.facing)):
			return false
	if sandbox:
		return result.winner==-1
	for side in 2:
		var survived := false
		for id: int in reserves.commands[side]:
			if units[id].has("pos") and not _killed(shot,id):
				survived = true
		var eliminated: bool = result.winner in [Deck.DRAW,1-side]
		if survived and eliminated:
			return false
		if not survived and not eliminated and (side==seat or not fog):
			return false
	return true

## Count only contacts disclosed to this seat, including those lost during
## the move. They must fit some six-card deck with a command, even before reveal.
func _fits_deck(result: Dictionary,disclose: bool) -> bool:
	var seen := _identified.duplicate()
	for event: Variant in result.events:
		if event is Dictionary and event.get("kind")=="spotted" and event.get("id") is int:
			seen[event.id] = true
	var counts := {}
	var required := 1
	for id in result.units.size():
		if _side(id)==seat:
			continue
		var item: Dictionary = result.units[id]
		if not seen.has(id) and not item.has("hp") and not item.has("last"):
			continue
		var spec: Dictionary = config.roster[reserves.types[id]]
		var prior: int = counts.get(spec.code,0)
		if prior%int(spec.copies)==0 and (spec.code!="CMD" or prior>0):
			required += 1
		if required>Deck.LIMIT or (disclose and prior>=result.decks[1-seat].count(spec.code)*int(spec.copies)):
			return false
		counts[spec.code] = prior+1
	return true

## Cargo is a relation between one living infantry slot and one friendly
## carrier. The fog opponent never receives a manifest, even on a kill.
func _valid_manifest(result: Dictionary,hit: Dictionary) -> bool:
	var loaded := {}
	for id in result.units.size():
		var item: Dictionary = result.units[id]
		if item.has("aboard"):
			if not item.aboard is int or (result.has("paused") and _side(id)!=seat):
				return false
			var carrier: int = item.aboard
			if carrier<0 or carrier>=result.units.size() or loaded.has(carrier) or _side(carrier)!=_side(id) \
					or config.roster[reserves.types[id]].vehicle or config.roster[reserves.types[carrier]].code!="IFV" \
					or not result.units[carrier].has("pos"):
				return false
			loaded[carrier] = true
		if revision<0:
			continue
		var old := units[id]
		if old.get("aboard")==item.get("aboard"):
			continue
		if old.has("aboard") and _killed(hit,old.aboard):
			if item.get("hp")!=0:
				return false
			continue
		if result.events.is_empty() or not result.events[0] is Dictionary:
			return false
		var event: Dictionary = result.events[0]
		if event.get("kind")=="purchased" and item.get("aboard")==result.active and not old.has("hp"):
			continue
		if event.get("kind") not in TRANSPORT or event.get("id")!=id or _side(id)!=team:
			return false
	return true

## Only the owner can verify private orders and their exact payments.
## Work on a detached queue until the whole result has passed validation.
func _project_recovery(result: Dictionary,hit: Dictionary,work: Recovery) -> bool:
	if revision<0 or terrain.income.is_empty():
		return pending_order.get("kind")!="recover"
	if not result.get("economy") is Dictionary or not result.economy.get("control") is Array \
			or result.economy.control.size()!=terrain.income.size():
		return false
	var control: Array = result.economy.control
	var paying: bool = result.turn==turn+1 and team==seat and result.winner<0
	var funds: int = economy.credits
	if paying:
		funds += Territory.income(terrain,control,seat)
	work.jobs = recovery.jobs.duplicate(true)
	if pending_order.get("kind")=="recover":
		var id: int = pending_order.get("id",-1)
		if not paying or recovery_error(id)!="" or not hit.is_empty():
			return false
		work.start(id,turn,units[id].hp)
	work.interrupt(pending_order)
	for id: int in work.jobs.keys():
		if _after_hit(hit,id,_health[id])!=_health[id]:
			work.jobs.erase(id)
	work.resolve(terrain,reserves,config.roster,result.units,control,seat if paying else -1,turn,funds)
	return true

## A visible opponent may finish an installment at their own turn end.
## Their order, budget and payment history are never disclosed.
func _visible_recovery(result: Dictionary,id: int,hp: int) -> bool:
	var item: Dictionary = result.units[id]
	if revision<0 or terrain.income.is_empty() or team==seat or _side(id)!=team or result.turn!=turn+1 \
			or result.winner>=0 or hp!=_health[id] or not item.has("pos") or units[id].get("pos")!=item.pos:
		return false
	var zone := terrain.cells[item.pos].zone
	if zone not in terrain.homes:
		return false
	var i := terrain.income.keys().find(zone)
	if economy.control[i]!=team or result.economy.control[i]!=team:
		return false
	var maximum := int(config.roster[reserves.types[id]].hp)
	return item.hp==mini(maximum,hp+int(terrain.preset.recovery.hp))

## Combat can remove a carrier and its squad in the same revision.
func _valid_combat(result: Dictionary,hit: Dictionary,work: Recovery) -> bool:
	if result.has("timing"):
		if seat!=1 or terrain.income.is_empty() or not result.timing is Array:
			return false
		var timer := MatchClock.new(clock_settings(),first_side)
		if not timer.valid_words(result.timing,result.has("paused")):
			return false
	if winner>=0 or not result.get("winner") is int or not _valid_arrivals(result):
		return false
	var disclose: bool = result.winner>=0 and not terrain.income.is_empty()
	if disclose!=result.has("decks"):
		return false
	if disclose and (not result.decks is Array or not Deck.valid_pair(config.roster,result.decks) \
			or result.decks[seat]!=reserves.decks[seat]):
		return false
	if sandbox and result.winner!=-1:
		return false
	if not sandbox and not terrain.income.is_empty() and not _fits_deck(result,disclose):
		return false
	if hit.is_empty():
		if result.winner==Deck.DRAW:
			if not disclose or revision>=0 or not Deck.unarmed(result.decks[0]) or not Deck.unarmed(result.decks[1]):
				return false
		elif result.winner!=-1 or pending_order.get("kind") in ["attack","shell"]:
			return false
	elif hit.get("kind")=="shell":
		if not _valid_shell(result,hit):
			return false
	elif not _valid_hit(result,hit):
		return false
	if not _valid_manifest(result,hit) or not _project_recovery(result,hit,work):
		return false
	for id in range(_health.size()):
		var item: Dictionary = result.units[id]
		var hp: int = _after_hit(hit,id,_health[id])
		if revision>=0 and units[id].has("aboard") and _killed(hit,units[id].aboard):
			hp = 0
		if hp==0:
			if item.get("hp")!=0 or item.has("pos"):
				return false
			continue
		if not item.has("pos") and not item.has("aboard"):
			if item.has("hp"):
				return false
			continue
		var sighting := result.has("paused") and _side(id)!=seat and revision>=0 and not units[id].has("pos")
		if not item.get("hp") is int or item.hp<=0 or (not sandbox and item.hp>config.roster[reserves.types[id]].hp):
			return false
		if work.payments.has(id):
			hp = work.payments[id].remaining
		if not sighting and item.hp!=hp and not _visible_recovery(result,id,hp):
			return false
		var ready: int = units[id].get("primary_ready",0) if revision>=0 else 0
		if not hit.is_empty() and team==seat and id==pending_order.id \
				and (pending_order.get("kind")=="shell" or pending_order.get("ammo","") in ["AP","HE"] or pending_order.get("missile",false)):
			ready = Gun.next_primary_turn(self,units[id].code)
		if ready==0:
			if item.has("primary_ready"):
				return false
		elif not item.get("primary_ready") is int or item.primary_ready!=ready:
			return false
	return true

## A non-combat finish follows the last validated snapshot on the same
## stream. Never replace the battlefield with host-only information.
func conclude(reason: End,decks: Array) -> bool:
	if winner>=0 or decision_winner(reason)<0 or revision<0 or terrain.income.is_empty():
		return false
	if sandbox:
		if reason not in [End.FIRST_SEAT_SURRENDERED,End.SECOND_SEAT_SURRENDERED] or decks!=[[],[]]:
			return false
	elif not Deck.valid_pair(config.roster,decks) or decks[seat]!=reserves.decks[seat] \
			or not _fits_deck({"units":units,"events":[],"decks":decks},true):
		return false
	if reason==End.EXHAUSTED and Host.Battle.can_still_fight(self):
		return false
	reserves.decks[1-seat] = decks[1-seat].duplicate()
	winner = decision_winner(reason)
	end_reason = reason
	revision += 1
	impact.clear()
	pending_order.clear()
	return true

func _accept_combat(result: Dictionary,hit: Dictionary) -> void:
	opening = null
	if result.has("decks"):
		reserves.decks[1-seat] = result.decks[1-seat].duplicate()
	for id in result.units.size():
		if result.units[id].has("pos") or result.units[id].has("last") or result.units[id].has("aboard"):
			_identified[id] = true
	for event: Dictionary in result.events:
		if event.kind=="spotted":
			_identified[event.id] = true
	for id: int in _identified:
		if _side(id)!=seat:
			observed[config.roster[reserves.types[id]].code] = true
	winner = result.winner
	impact = hit.duplicate()
	for id in result.units.size():
		if result.units[id].has("hp"):
			_health[id] = result.units[id].hp
	for victim: Dictionary in hit.get("hits",[]):
		_health[victim.id] = victim.remaining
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
	if snapshot and item.has("aboard"):
		return item.size()==5+int(item.has("primary_ready")) and item.get("hp") is int and item.hp>0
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

## A transport event always names the infantry slot. Its previous carrier
## and the resulting position determine the only possible transition.
func _transport_matches(result: Dictionary,event: Dictionary) -> bool:
	if revision<0 or not event.get("id") is int or not event.get("pos") is Vector2i:
		return false
	var rider: int = event.id
	if rider<0 or rider>=units.size() or _side(rider)!=team:
		return false
	var actor: int = rider if event.kind=="board" else units[rider].get("aboard",-1)
	if actor<0 or not units[actor].has("pos") or (team==seat and (pending_order.get("kind")!=event.kind \
			or pending_order.get("id")!=actor or pending_order.get("dest")!=event.pos)):
		return false
	# Full visibility hides the opponent's MP. Validate their terrain and
	# occupancy against the profile's upper bound. Only the host spends MP.
	var board := Host.MatchState.new(config,false)
	board.team = team
	board.active = active
	board.units = units.duplicate(true)
	board.occupied = occupied
	if team!=seat:
		board.units[actor].left = int(board.units[actor].mp)
	var info := board.transport_preview(event.kind,actor,event.pos)
	if info.error!="" or info.rider!=rider:
		return false
	if event.kind=="exit":
		if result.active!=rider or result.turn!=turn or result.team!=team:
			return false
	elif result.active!=-1 or result.turn!=turn+1 or result.team!=1-team:
		return false
	var item: Dictionary = result.units[rider]
	if event.kind=="board":
		return item.get("aboard")==info.carrier
	return item.get("pos")==event.pos and item.facing==info.facing and (team!=seat or item.left==info.left)

func _full_transport(result: Dictionary,event: Dictionary) -> bool:
	if result.events.size()!=1 or event.size()!=7 or event.get("turn")!=turn or event.get("team")!=team \
			or event.get("revision")!=result.revision or event.get("rules")!=result.rules or not _transport_matches(result,event):
		return false
	for id in units.size():
		if id==event.id:
			continue
		var old := units[id]
		var item: Dictionary = result.units[id]
		if old.get("pos")!=item.get("pos") or old.get("facing")!=item.get("facing"):
			return false
		if _side(id)==seat and item.has("pos") and item.left!=(int(old.mp) if result.team!=team and result.team==seat else old.left):
			return false
	return true

## A revision describes one action. Its final changes must agree with the
## filtered board, including private balances only where this seat sees them.
func _consistent_result(view: Dictionary) -> bool:
	if view.revision == 0:
		return view.turn == 1 and view.team == first_side and view.active == -1
	var kind: String = view.events[0].kind
	if kind in TRANSPORT:
		return _full_transport(view,view.events[0])
	if pending_order.get("kind") in TRANSPORT:
		return false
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
		if item.has("aboard"):
			if own:
				if opening.formation.get(id,{}).get("aboard")!=item.aboard:
					return false
			else:
				enemy_budget -= int(config.roster[reserves.types[id]].price)
			continue
		if own and (item.has("pos")!=opening.formation.has(id) or opening.formation.get(id,{}).has("aboard")):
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
				# The two painted deployment areas are farther apart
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
	var cargo := -1
	if buying:
		for id in result.units.size():
			if result.units[id].get("aboard")==result.active:
				cargo = reserves.types[id]
		if team==seat and pending_order.get("cargo",-1)!=cargo:
			return false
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
		if buying and item.get("aboard")==result.active:
			var free := reserves.available(units,team,cargo) if own else reserves.unused(units,team,cargo)
			if before or free.is_empty() or free[0]!=id:
				return false
			continue
		if not buying or id!=result.active:
			if before!=present:
				return false
			continue
		if before or not item.has("pos"):
			return false
		var index := reserves.types[id]
		var spawn := terrain.spawns.find(item.pos)
		var available := reserves.available(units,team,index) if own else reserves.unused(units,team,index)
		if spawn<0 or item.facing!=terrain.inward(spawn) or occupied.has(item.pos) or available.is_empty() or available[0]!=id:
			return false
		if economy.control[terrain.income.keys().find(terrain.homes[spawn])]!=team:
			return false
		if own and (pending_order.get("index")!=index or pending_order.get("spawn")!=spawn \
				or item.left!=config.roster[index].mp or purchase_error(index,spawn,cargo)!=""):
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

func _valid_economy(result: Dictionary,fog: bool,work: Recovery) -> bool:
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
		var previous: int = economy.phases[i] if revision>=0 and i<economy.phases.size() else Territory.Phase.OUTSIDE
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
		if not owner is int or owner not in [seat,1-seat,Territory.Owner.CONTESTED,Territory.Owner.NEUTRAL]:
			return false
		if revision<0 and opening:
			var home := terrain.homes.find(zones[i])
			if owner!=home: # Non-home sectors start neutral (-1).
				return false
		elif revision>=0 and result.turn==turn and result.winner<0 and economy.control[i]!=owner:
			# During an activation only the acting side can lose a contribution.
			var before: int = economy.control[i]
			if before!=team and not (before==Territory.Owner.CONTESTED and owner==1-team):
				return false
		if owner==Territory.Owner.NEUTRAL and contributors>0:
			return false
		if owner in [seat,Territory.Owner.CONTESTED] and contributors==0:
			return false
		if owner==Territory.Owner.CONTESTED:
			hidden -= maxi(0,contributors-visible)
		elif owner==1-seat:
			hidden -= maxi(0,contributors+1-visible)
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
		elif not sandbox and pending_order.get("kind")=="purchase":
			expected -= int(config.roster[pending_order.index].price)
			if pending_order.has("cargo"):
				expected -= int(config.roster[pending_order.cargo].price)
	return data.credits==expected-work.spent

## Require revision zero first, then one complete result per reliable packet.
## Validate into temporary collections before replacing the current board.
func apply_snapshot(view: Dictionary, expected_request: int) -> bool:
	if view.size()!=9+int(view.has("timing"))+int(view.has("economy"))+int(view.has("decks")) or not view.get("units") is Array or not view.get("events") is Array:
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
		if not item.has("pos") and not item.has("aboard"):
			pieces.append(item.duplicate())
			continue
		if item.has("pos") and positions.has(item.pos):
			return false
		var piece: Dictionary = config.roster[reserves.types[item.id]].duplicate(true)
		piece.merge(item,true)
		pieces.append(piece)
		if item.has("pos"):
			positions[item.pos] = item.id
	if view.active >= pieces.size() or (view.active >= 0 and (pieces[view.active].team != view.team or not pieces[view.active].has("pos"))):
		return false
	var hit := {}
	for event: Variant in view.events:
		if event is Dictionary and event.get("kind")=="shell":
			if view.events.size()!=1:
				return false
			hit = event
		elif event is Dictionary and event.get("kind")=="hit":
			if view.events.size()!=1 or event.size()!=9 or event.get("revision")!=view.revision \
					or event.get("team")!=team or event.get("rules")!=view.rules:
				return false
			hit = event
		elif event is Dictionary and event.get("kind") in TRANSPORT:
			if view.events.size()!=1:
				return false
		elif not _valid_event(event,view):
			return false
	var work := Recovery.new()
	if not _valid_combat(view,hit,work) or not (_consistent_result(view) if hit.is_empty() else _hit_balances(view)):
		return false
	if not _valid_economy(view,false,work):
		return false
	recovery = work
	_accept_combat(view,hit)
	economy = view.get("economy",{}).duplicate(true)
	units = pieces
	occupied = positions
	revision = view.revision
	team = view.team
	turn = view.turn
	active = view.active
	last_request = expected_request
	if hit.get("kind")=="shell":
		events.append(hit.merged({"team":1-team if winner<0 else team}))
	else:
		events.append_array(view.events.duplicate(true))
	return true

## The agreed public setup is projected once, before the first private
## order. No opponent order log, cooldown or authority is retained.
func start_test(public: Host.MatchState) -> void:
	sandbox = true
	first_side = public.team
	reserves.copy_test_slots(public.reserves)
	_health.clear()
	for index in reserves.types:
		_health.append(int(config.roster[index].hp))
	var result := _test_projection(public)
	_accept_combat(result,{})
	load_contacts(result)

func _test_projection(public: Host.MatchState) -> Dictionary:
	var pieces := []
	for u in public.units:
		var piece := {}
		for key: String in ["pos","facing","hp","aboard","primary_ready","left"]:
			if u.has(key) and (u.team==seat or key not in ["left","primary_ready"]):
				piece[key] = u[key]
		pieces.append(piece)
	return {"turn":public.turn,"team":public.team,"units":pieces,"winner":-1,"revision":0,"active":-1,
		"paused":false,"events":[],"economy":public.territory.summary(public.units,public.turn,seat)}

func _resize_memory(_size: int) -> void:
	pass

func apply_test(result: Dictionary,expected: int) -> bool:
	if not sandbox or not result.get("turn") is int or result.turn not in [turn,turn+1]:
		return false
	if result.turn==turn:
		return apply_snapshot(result,expected)
	var size := units.size()
	var commands := reserves.commands[1-team].size()
	extend_test_slots(1-team)
	_resize_memory(units.size())
	for i in config.roster.size():
		_health.append(int(config.roster[i].hp))
	if apply_snapshot(result,expected):
		return true
	units.resize(size)
	_health.resize(size)
	reserves.types.resize(size)
	reserves.sides.resize(size)
	reserves.commands[1-team].resize(commands)
	_resize_memory(size)
	return false
