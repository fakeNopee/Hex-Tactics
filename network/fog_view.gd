extends "res://network/drill_view.gd"

## Validate one recipient's result in isolation before touching the board.
const Fog := preload("res://simulation/fog_drill.gd")
const Codec := preload("res://network/fog_codec.gd")
var _previous: Array = []
var _observed_action := false

func _init(player: int,settings: Dictionary = {}) -> void:
	super(player,Fog.public_settings(settings))

func _valid_slots(items: Array,current_turn: int) -> bool:
	if items.size()!=reserves.types.size():
		return false
	var taken := {}
	for id in range(items.size()):
		if not items[id] is Dictionary:
			return false
		var item: Dictionary = items[id]
		var mine := _side(id)==seat
		if item=={"hp":0} and item.hp is int:
			continue
		if item.is_empty():
			continue
		if item.has("aboard"):
			if not mine or item.size()!=2+int(item.has("primary_ready")) or not item.get("hp") is int or item.hp<=0:
				return false
			continue
		if not mine and item.has("last"):
			if item.size()!=2 or not item.last is Vector2i or not _allowed_position(id,item.last) \
					or not item.get("age") is int or item.age<0 or item.age>=current_turn:
				return false
			continue
		if item.size()!=3+int(mine)+int(item.has("primary_ready")) or not item.get("pos") is Vector2i or not _allowed_position(id,item.pos) \
				or taken.has(item.pos) or not item.get("facing") is int or item.facing<0 or item.facing>5:
			return false
		if mine and (not item.get("left") is int or item.left<0 or item.left>config.roster[reserves.types[id]].mp):
			return false
		taken[item.pos] = true
	return true

## Acknowledgments must match the order actually sent, including MP and
## facing. Replay only the accepted prefix on the previous permitted board.
func _matches_order(result: Dictionary,steps: Array[Vector2i]) -> bool:
	var order := pending_order.duplicate(true)
	if order.is_empty() or order.kind=="end" or order.id!=result.active:
		return false
	if order.kind=="move":
		if steps.is_empty() or result.paused!=(steps.size()<order.path.size()) or steps!=order.path.slice(0,steps.size()):
			return false
		if result.paused:
			var blocker := false
			for report: Dictionary in result.events:
				if report.kind=="spotted" and order.path.find(report.pos,steps.size())>=0:
					blocker = true
			if not blocker:
				return false
		order.path = steps
	elif result.paused:
		return false
	elif order.kind=="swap":
		if swap_preview(order.id,order.ally).error!="" or steps!=[units[order.ally].pos,units[order.id].pos]:
			return false
	elif order.kind!="face" or not steps.is_empty():
		return false
	var copy := Host.MatchState.new(config,false)
	copy.units = units.duplicate(true)
	copy.occupied = occupied.duplicate()
	copy.team = seat
	copy.active = active
	order.team = seat
	order.revision = 0
	if copy.submit(order)!="":
		return false
	for id in range(copy.units.size()):
		if _side(id)==seat and copy.units[id].has("pos"):
			var u := copy.units[id]
			var actual: Dictionary = result.units[id]
			if actual.get("pos")!=u.pos or actual.facing!=u.facing or actual.left!=u.left:
				return false
	return true

func _clear_nearby(items: Array) -> void:
	for id in range(items.size()):
		if not items[id].has("last"):
			continue
		for friend in range(items.size()):
			if _side(friend)==seat and items[friend].has("pos") and distance(items[friend].pos,items[id].last)<=1:
				items[id] = {}
				break

## Replay sightings without filling in any unknown part of a route.
func _observations_match(result: Dictionary) -> bool:
	var expected := _previous.duplicate(true)
	var steps: Array[Vector2i] = []
	var exiting: bool = team==seat and pending_order.get("kind")=="exit"
	for event: Variant in result.events:
		if not event is Dictionary or event.size()!=3 or not event.get("kind") is String \
				or not event.get("id") is int or event.id<0 or event.id>=expected.size() \
				or not event.get("pos") is Vector2i or not _allowed_position(event.id,event.pos):
			return false
		var item: Dictionary = expected[event.id]
		var own := _side(event.id)==seat
		if exiting and event.kind not in ["exit","spotted"]:
			return false
		match event.kind:
			"exit":
				if not exiting or event!=result.events[0] or not item.has("aboard") or not _transport_matches(result,event):
					return false
				expected[event.id] = result.units[event.id].duplicate()
			"purchased":
				if not own or event!=result.events[0] or event.id!=result.active or not item.is_empty() \
						or pending_order.get("kind")!="purchase" or result.units[event.id].get("pos")!=event.pos:
					return false
				expected[event.id] = result.units[event.id].duplicate()
				for id in result.units.size():
					if result.units[id].get("aboard")==event.id:
						expected[id] = result.units[id]
			"spotted":
				if own or item.has("pos") or _health[event.id]==0:
					return false
				expected[event.id] = {"pos":event.pos}
			"lost":
				if own or item.get("pos")!=event.pos:
					return false
				expected[event.id] = {"last":event.pos,"age":0}
			"step","turned":
				if not item.has("pos") or _side(event.id)!=team:
					return false
				if own:
					var mover: int = pending_order.get("ally",-1) if not steps.is_empty() and pending_order.get("kind")=="swap" else result.active
					if event.id!=mover:
						return false
				if event.kind=="step":
					if not _allowed_step(event.id,item.pos,event.pos):
						return false
					if own:
						steps.append(event.pos)
				elif item.pos!=event.pos or result.events.size()!=1:
					return false
				item.pos = event.pos
				item.erase("facing")
			_: return false
		_clear_nearby(expected)
	for id in range(expected.size()):
		var item: Dictionary = expected[id]
		var actual: Dictionary = result.units[id]
		if item.has("pos"):
			if item.pos!=actual.get("pos") or (item.has("facing") and item.facing!=actual.facing):
				return false
			if _side(id)==seat and (team!=seat or exiting or pending_order.get("kind")=="purchase") and item.left!=actual.left:
				return false
		elif item!=actual:
			return false
	if exiting:
		return not result.paused and result.events[0].kind=="exit"
	if team==seat and pending_order.get("kind")=="purchase":
		return not result.paused and steps.is_empty() and result.events[0].kind=="purchased"
	return team!=seat or _matches_order(result,steps)

## Shots and passes can both expire a signature. Only the firing unit
## can become newly visible without a move. A killed observer can lose
## several contacts at once. No part of a hidden trajectory is required.
func _boundary(result: Dictionary,hit: Dictionary) -> bool:
	var shot := not hit.is_empty()
	var shell: bool = hit.get("kind")=="shell"
	var advance := int(result.winner<0)
	if result.turn!=turn+advance or result.team!=(1-team if advance else team) or result.active!=-1 or result.paused:
		return false
	var transfer: bool = team==seat and pending_order.get("kind") in TRANSPORT
	if team==seat and not shot and not transfer and pending_order.get("kind") not in ["end","recover"]:
		return false
	var reports: Array = result.events
	var start := int(shot)
	if transfer:
		if not reports[0] is Dictionary or reports[0].size()!=3 or reports[0].get("kind")!=pending_order.kind \
				or not _transport_matches(result,reports[0]):
			return false
		start = 1
	elif not shot and team!=seat and not _observed_action:
		if reports.front()=={"kind":"hidden"}:
			start = 1
		elif reports.size()==1:
			return false
	if reports.size()<start+advance or (advance and reports.back()!={"kind":"turn"}):
		return false
	var expected := _previous.duplicate(true)
	for id in range(expected.size()):
		var item: Dictionary = expected[id]
		if transfer and id==reports[0].id:
			expected[id] = result.units[id]
			continue
		if shot and item.has("aboard") and _killed(hit,item.aboard):
			expected[id] = {"hp":0}
			continue
		if item.has("age"):
			item.age += advance
		if not item.has("pos"):
			continue
		if shot:
			item.hp = _after_hit(hit,id,item.hp)
			if item.hp==0:
				expected[id] = {"hp":0}
				continue
		if advance and _side(id)==team and result.units[id].has("pos"):
			# The shared combat validator already checked this HP change.
			item.hp = result.units[id].hp
		if shot and _side(id)==team:
			# Facing and the owner's clock were validated against the shot.
			item.facing = result.units[id].get("facing",item.facing)
			if result.units[id].has("primary_ready"):
				item.primary_ready = result.units[id].primary_ready
		if advance and result.team==seat and _side(id)==seat:
			item.left = int(config.roster[reserves.types[id]].mp)
	var changed := {}
	var expired := false
	var observed_transfer := false
	for index in range(start,reports.size()-advance):
		var event: Variant = reports[index]
		if not event is Dictionary or event.size()!=3 or not event.get("id") is int or event.id<0 \
				or event.id>=expected.size() or _side(event.id)==seat or changed.has(event.id) \
				or not event.get("pos") is Vector2i or not cells.has(event.pos):
			return false
		changed[event.id] = true
		var old: Dictionary = expected[event.id]
		match event.get("kind"):
			"spotted":
				if old.has("pos") or result.units[event.id].get("pos")!=event.pos:
					return false
				if shot and _side(event.id)!=team:
					return false
				if not shot and not transfer:
					if team==seat or observed_transfer or start>0 or config.roster[reserves.types[event.id]].vehicle:
						return false
					observed_transfer = true
				if transfer and pending_order.kind=="board":
					return false
				expected[event.id] = result.units[event.id]
			"lost":
				if old.get("pos")!=event.pos:
					return false
				if shell:
					# One blast can remove several observers at once.
					pass
				elif team==seat and not transfer:
					if expired or not Gun.armed(units[event.id].code):
						return false
					expired = true
				elif not shot and not transfer:
					if observed_transfer or start>0 or config.roster[reserves.types[event.id]].vehicle:
						return false
					observed_transfer = true
				elif shot and hit.remaining!=0:
					return false
				expected[event.id] = {"last":event.pos,"age":advance}
			_: return false
	_clear_nearby(expected)
	return result.units==expected

func _valid_transition(result: Dictionary,hit: Dictionary) -> bool:
	if revision==-1:
		for id in range(result.units.size()):
			var item: Dictionary = result.units[id]
			if item.is_empty():
				continue
			if item.has("aboard") and opening:
				continue
			if item.has("last") or (_side(id)==seat and (not item.has("pos") or item.left!=config.roster[reserves.types[id]].mp or (not opening and item.facing!=terrain.inward(seat)))):
				return false
		return result.team==first_side and result.turn==1 and result.last_request==0 and result.active==-1 \
			and not result.paused and result.events.is_empty()
	if result.last_request!=last_request+int(team==seat) or result.events.is_empty():
		return false
	if result.team!=team or not hit.is_empty():
		return _boundary(result,hit)
	if result.turn!=turn or (team!=seat and (result.active!=-1 or result.paused)):
		return false
	if result.events==[{"kind":"control"}]:
		return team!=seat and not economy.is_empty() and result.units==_previous \
			and result.economy.control!=economy.control
	if team==seat and pending_order.get("kind") not in ["purchase","exit"] and not can_act(result.active):
		return false
	return _observations_match(result)

func apply_snapshot(result: Dictionary,expected_request: int) -> bool:
	if result.size()!=10+int(result.has("timing"))+int(result.has("economy"))+int(result.has("decks")) or not result.get("units") is Array or not result.get("events") is Array \
			or not result.get("paused") is bool or (not sandbox and result.events.size()>Codec.MAX_REPORTS):
		return false
	for key: String in ["revision","rules","turn","team","active","last_request"]:
		if not result.get(key) is int:
			return false
	var hit := {}
	if not result.events.is_empty() and result.events[0] is Dictionary and result.events[0].get("kind") in ["hit","shell"]:
		hit = result.events[0]
		if hit.kind=="hit" and hit.size()!=6:
			return false
	var work := Recovery.new()
	if result.revision!=revision+1 or result.rules!=Host.Battle.COMBAT_REVISION or result.last_request!=expected_request \
			or result.team not in [0,1] or not _valid_slots(result.units,result.turn) \
			or not _valid_combat(result,hit,work) or not _valid_transition(result,hit) or not _valid_economy(result,true,work):
		return false
	recovery = work
	_accept_combat(result,hit)
	_observed_action = result.team==team and team!=seat and revision>=0
	for report: Dictionary in result.events:
		var event := report.duplicate()
		event.team = team
		if event.kind=="turn":
			event.team = result.team
		elif event.kind!="hit" and event.has("id"):
			event.team = _side(event.id)
		event.turn = result.turn if event.kind=="turn" else turn
		events.append(event)
	_previous = result.units.duplicate(true)
	load_contacts(result)
	last_request = expected_request
	return true

func _test_projection(public: Host.MatchState) -> Dictionary:
	var result := Fog.new({},false,[],[],public.team,public).snapshot(seat)
	result.winner = -1
	_previous = result.units.duplicate(true)
	return result

func _resize_memory(size: int) -> void:
	while _previous.size()<size:
		_previous.append({})
	_previous.resize(size)
