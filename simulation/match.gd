extends RefCounted

## Axial coordinates. Direction zero is east. Positive r runs toward the bottom.
const DIR := [Vector2i(1,0), Vector2i(0,1), Vector2i(-1,1), Vector2i(-1,0), Vector2i(0,-1), Vector2i(1,-1)]
const NONE := Vector2i(-9999,-9999)
const Terrain := preload("res://simulation/terrain.gd")
const Reserves := preload("res://simulation/reserves.gd")
const Deck := Reserves.Deck
const Recovery := preload("res://simulation/recovery.gd")
const Territory := preload("res://simulation/territory.gd")
const BASE_DATA := "res://data/drill.json"
const MAPS := {
	"Mud Valley":"res://data/mud_valley.json",
	"Mud Valley XL":"res://data/mud_valley_xl.json",
	"Three Crossings":"res://data/three_crossings.json",
}
const BLOCKED := -1
const TRANSPORT := ["board","unload","exit"]
var sandbox := false
var config: Dictionary
var terrain: Terrain
var reserves: Reserves
var territory: Territory
var economy: Dictionary = {}
var recovery := Recovery.new()
var cells: Dictionary:
	get: return terrain.cells
var units: Array[Dictionary] = []
const RULES_REVISION := 2
var events: Array[Dictionary] = []
var orders: Array[Dictionary] = []
var team := 0
var active := -1
var turn := 1
var revision := 0
# A non-combat finish changes no pieces, orders, turns or payments.
enum End { NONE, TIME, EXHAUSTED, FIRST_SEAT_SURRENDERED, SECOND_SEAT_SURRENDERED }
const END_TEXT := ["","Time expired","Neither side can deal damage"]
var end_reason := End.NONE
var width: int
var height: int
var occupied: Dictionary = {}

## Private ownership uses stable seat indices. Public colors follow the
## physical starting sector even when the host plays Red.
const SIDE_NAMES := ["Blue","Red"]

func color_id(player: int) -> int:
	return 1-player if terrain.preset.get("swap_starts",false) else player

func side_name(player: int) -> String:
	return SIDE_NAMES[color_id(player)]

func end_text() -> String:
	if end_reason in [End.FIRST_SEAT_SURRENDERED,End.SECOND_SEAT_SURRENDERED]:
		return side_name(1-decision_winner(end_reason))+" surrendered"
	return END_TEXT[end_reason]

## Either network seat can concede regardless of whose clock is running.
func decision_winner(reason: End) -> int:
	match reason:
		End.FIRST_SEAT_SURRENDERED: return 1
		End.SECOND_SEAT_SURRENDERED: return 0
		End.TIME: return 1-team
		End.EXHAUSTED: return Deck.DRAW
	return -1

## Keep the small Ridge Pass scenario as the default simulation fixture.
static func fixture(crossings: bool = false,valley: bool = false) -> Dictionary:
	return map_fixture(("Mud Valley" if valley else "Three Crossings") if crossings else "Ridge Pass")

static func map_fixture(title: String) -> Dictionary:
	if title!="Ridge Pass" and not MAPS.has(title):
		return {}
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(BASE_DATA))
	if not raw is Dictionary or not raw.get("roster") is Array or not raw.get("terrain") is Dictionary:
		return {}
	var data: Dictionary = raw
	if MAPS.has(title):
		var layout_data: Variant = JSON.parse_string(FileAccess.get_file_as_string(MAPS[title]))
		if not layout_data is Dictionary or not data.get("reinforcements") is Array:
			return {}
		var layout: Dictionary = layout_data
		if layout.get("name")!=title:
			return {}
		data.columns = layout.width if layout.has("width") else layout.size
		data.rows = layout.height if layout.has("height") else layout.size
		data.roster.append_array(data.reinforcements)
		for spec: Dictionary in data.roster:
			if not spec.get("reserve_only",false):
				spec.offset = layout.offsets[spec.code]
			spec.copies = int(layout.copies[spec.code])
		layout.erase("offsets")
		data.terrain.merge(layout,true)
	data.erase("reinforcements")
	return data

func _init(settings: Dictionary = {}, deploy: bool = true, picks: Array = [],armies: Array = [],first: int = 0,landscape: Terrain = null) -> void:
	config = settings if not settings.is_empty() else fixture()
	width = maxi(15, int(config.columns))
	height = maxi(11, int(config.rows))
	terrain = landscape if landscape else Terrain.new(config.terrain,width,height)
	reserves = Reserves.new(config.roster)
	if not deploy:
		return
	team = first
	assert(picks.is_empty() or Deck.valid_pair(config.roster,picks))
	for side in range(2):
		reserves.decks[side] = Deck.starter(config.roster) if picks.is_empty() else picks[side].duplicate()
		if not armies.is_empty():
			continue
		# Fixed positions are retained for Ridge Pass and regression fixtures.
		for spec: Dictionary in config.roster:
			if spec.get("reserve_only",false):
				continue
			if spec.code not in reserves.decks[side]:
				units.append({"team":side,"code":spec.code})
				continue
			var r := int(spec.offset[1])
			var p := Vector2i(int(spec.offset[0])-terrain.row_shift(r),r)
			if side == 1:
				p = -p
			var u := spec.duplicate(true)
			u.merge({"pos":p, "team":side, "facing":terrain.inward(side), "left":int(u.mp)})
			occupied[p] = units.size()
			units.append(u)
	for id in range(units.size(),reserves.types.size()):
		var side := reserves.sides[id]
		var spec: Dictionary = config.roster[reserves.types[id]]
		var unit := {"team":side,"code":spec.code}
		if not armies.is_empty() and armies[side].has(id):
			unit.merge(spec)
			unit.merge(armies[side][id])
			unit.left = int(spec.mp)
			if unit.has("pos"):
				occupied[unit.pos] = id
		units.append(unit)
	if not terrain.income.is_empty():
		territory = Territory.new(terrain,units,first)
		economy = territory.summary(units,turn,team)

func label(p: Vector2i) -> String:
	if not cells.has(p):
		return "—"
	var col := p.x + terrain.row_shift(p.y) + floori(width/2.0) + 1
	var letters := ""
	while col > 0:
		letters = String.chr(65+(col-1)%26) + letters
		col = floori((col-1)/26.0)
	return letters + str(p.y+floori(height/2.0)+1)

## Inverse of label, independent of the current camera or starting side.
func point_for_label(value: String) -> Vector2i:
	var text := value.to_upper()
	var col := 0
	var row := 0
	for i in text.length():
		var c := text.unicode_at(i)
		if c>=65 and c<=90 and row==0:
			col = col*26+c-64
			if col>width:
				return NONE
		elif col>0 and c>=48 and c<=57:
			row = row*10+c-48
			if row==0 or row>height:
				return NONE
		else:
			return NONE
	if row==0:
		return NONE
	var r := row-1-floori(height/2.0)
	var p := Vector2i(col-1-floori(width/2.0)-terrain.row_shift(r),r)
	return p if cells.has(p) else NONE

## An embarked squad keeps its original slot, HP and absolute reload turn.
## Only it references the carrier. There is no second ground occupant.
func passenger(carrier: int) -> int:
	if carrier<0 or carrier>=units.size() or units[carrier].code!="IFV":
		return -1
	for id in units.size():
		if units[id].get("aboard")==carrier:
			return id
	return -1

func can_act(id: int) -> bool:
	return id >= 0 and id < units.size() and units[id].team == team and units[id].has("pos") and (active == -1 or active == id)

func first_available() -> int:
	for id in range(units.size()):
		if can_act(id):
			return id
	return -1

func cost(id: int, a: Vector2i, b: Vector2i, reverse: bool) -> int:
	if not cells.has(a) or not cells.has(b) or distance(a,b) != 1:
		return BLOCKED
	if terrain.crossing_error(a,b,units[id].mobility)!="":
		return BLOCKED
	var points := int(config.road_cost)
	if (terrain.flags(a,b) & Terrain.ROAD) == 0:
		var rates: Dictionary = terrain.preset.costs[units[id].mobility]
		var rise := maxi(0,terrain.cells[b].level-terrain.cells[a].level)
		points = int(rates[terrain.cells[b].ground])+rise*int(rates.uphill)
	return points + (int(config.reverse_extra) if reverse else 0)

func turn_price(id: int, facing: int) -> int:
	return 0 if units[id].facing == facing else int(config.turn_cost)

func swap_preview(id: int, ally: int) -> Dictionary:
	var result := {"error":"Swap unavailable","first":0,"second":0}
	if id == ally or not can_act(id) or ally < 0 or ally >= units.size() or units[ally].team != team or not units[ally].has("pos"):
		return result
	var a: Vector2i = units[id].pos
	var b: Vector2i = units[ally].pos
	if distance(a,b) != 1:
		return result
	var extra := int(config.get("swap_extra",2))
	var first := cost(id,a,b,false)
	var second := cost(ally,b,a,false)
	if first == BLOCKED or second == BLOCKED:
		result.error = terrain.crossing_error(a,b,units[id].mobility) if first==BLOCKED else terrain.crossing_error(b,a,units[ally].mobility)
		return result
	result.first = first+extra
	result.second = second+extra
	result.error = ""
	if result.first > units[id].left or result.second > units[ally].left:
		result.error = "Not enough MP to swap"
	return result

func _advance_turn() -> void:
	if territory:
		territory.pay(units,turn,team)
	team = 1-team
	active = -1
	turn += 1
	if sandbox:
		extend_test_slots(team)
	var refreshed: Array[int] = []
	for index in range(units.size()):
		var u := units[index]
		if u.team == team and u.has("pos"):
			u.left = int(u.mp)
			refreshed.append(index)
	_record("turn_started",refreshed)

static func distance(a: Vector2i,b: Vector2i) -> int:
	return Terrain.distance(a,b)

## Dijkstra for the range overlay, A* for a destination. Score ties favor fewer steps.
func search(id: int, rev: bool, goal: Vector2i = NONE) -> Dictionary:
	if id<0 or id>=units.size() or not units[id].has("pos"):
		return {}
	var origin: Vector2i = units[id].pos
	var queue: Array[Vector2i] = [origin]
	var best := {}
	var parent := {}
	var weight := cells.size()+1
	best[origin] = 0
	while not queue.is_empty():
		var idx := 0
		var minimum := 9223372036854775807
		for i in range(queue.size()):
			var c := queue[i]
			var score := int(best[c])
			if goal != NONE:
				score += distance(c,goal)*weight
			if score < minimum:
				minimum = score
				idx = i
		var a: Vector2i = queue.pop_at(idx)
		if a == goal:
			break
		for delta: Vector2i in DIR:
			var b := a+delta
			if not cells.has(b):
				continue
			var other := int(occupied.get(b,-1))
			if other >= 0 and units[other].team != units[id].team:
				continue
			var step := cost(id,a,b,rev)
			if step == BLOCKED:
				continue
			var score := int(best[a])+step*weight+1
			if goal == NONE and score >= (int(units[id].left)+1)*weight:
				continue
			if best.has(b) and best[b] <= score:
				continue
			best[b] = score
			parent[b] = a
			if b not in queue:
				queue.append(b)
	return parent

func path(id: int, goal: Vector2i, rev: bool) -> Array[Vector2i]:
	var route: Array[Vector2i] = []
	if id<0 or id>=units.size() or not units[id].has("pos") or goal == units[id].pos or not cells.has(goal):
		return route
	if terrain.entry_error(goal,units[id].mobility)!="":
		return [goal]
	var parents := search(id,rev,goal)
	if not parents.has(goal):
		return [goal]
	var cursor := goal
	while parents.has(cursor):
		route.push_front(cursor)
		cursor = parents[cursor]
	return route

## Evaluate the exact submitted path without modifying the match.
func preview(id: int, route: Array, rev: bool) -> Dictionary:
	var result := {"error":"", "balances":[], "facings":[], "bad":-1, "facing":0}
	if not can_act(id) or route.is_empty() or (rev and not units[id].vehicle):
		result.error = "Order unavailable"
		result.bad = 0
		return result
	var u := units[id]
	var a: Vector2i = u.pos
	var left := int(u.left)
	result.facing = u.facing
	for i in range(route.size()):
		var b: Vector2i = route[i]
		var side := DIR.find(b-a)
		var other := int(occupied.get(b,-1))
		var step := cost(id,a,b,rev)
		if not cells.has(b):
			result.error = "No connected route"
		elif side < 0:
			var reason := terrain.entry_error(b,u.mobility)
			result.error = "No connected route" if reason=="" else reason
		elif step == BLOCKED:
			result.error = terrain.crossing_error(a,b,u.mobility)
		elif other != -1 and other != id and (units[other].team != team or i == route.size()-1):
			result.error = "Occupied hex"
		if not result.error.is_empty():
			if result.bad < 0:
				result.bad = i
			break
		left -= step
		result.balances.append(left)
		if left < 0 and result.bad == -1:
			result.bad = i
		if not rev:
			result.facing = side
		result.facings.append(result.facing)
		a = b
	if result.bad >= 0 and result.error == "":
		result.error = "Beyond movement range"
	return result

func rules_revision() -> int:
	return RULES_REVISION

## Each revision identifies one accepted order. A swap is one atomic event.
func _record(kind: String, ids: Array[int]) -> void:
	var changes: Array[Dictionary] = []
	for id in ids:
		var u := units[id]
		changes.append({"id":id, "pos":u.pos, "facing":u.facing, "left":u.left})
	events.append({"revision":revision+1, "rules":rules_revision(), "kind":kind,
		"turn":turn, "team":team, "changes":changes})

## Ground movement and vehicle loading use the same terrain edges. Check
## only the current planning board. Every adjacent occupant is detected.
func transport_preview(kind: String,id: int,dest: Vector2i) -> Dictionary:
	var result := {"error":"Transport unavailable","rider":-1,"carrier":-1,"cost":0,"left":0,"facing":0}
	if kind not in TRANSPORT or not can_act(id) or not cells.has(dest):
		return result
	# A passenger can lead only while the activation is still unclaimed.
	# A fresh purchase, even with full MP, already activates its carrier.
	if kind=="exit" and active!=-1:
		return result
	var origin: Vector2i = units[id].pos
	var direction := DIR.find(dest-origin)
	if direction<0:
		return result
	var boarding := kind=="board"
	var carrier: int = occupied.get(dest,-1) if boarding else id
	if carrier<0 or units[carrier].code!="IFV" or units[carrier].team!=team:
		return result
	var rider := id if boarding else passenger(carrier)
	if rider<0 or units[rider].vehicle or (boarding and passenger(carrier)>=0):
		return result
	var step := cost(rider,origin,dest,false)
	if step==BLOCKED or (not boarding and occupied.has(dest)):
		result.error = "No legal exit" if not boarding else "Transport unavailable"
		return result
	if kind=="exit":
		result.left = int(units[rider].mp)-step
	if (boarding and step>units[id].left) or result.left<0:
		result.error = "Not enough MP"
		return result
	result.error = ""
	result.cost = step if kind!="unload" else 0
	result.rider = rider
	result.carrier = carrier
	result.facing = direction
	return result

func _transport(kind: String,id: int,dest: Vector2i) -> String:
	var info := transport_preview(kind,id,dest)
	if info.error!="":
		return info.error
	var squad := units[info.rider]
	if kind=="board":
		occupied.erase(squad.pos)
		squad.erase("pos")
		squad.erase("left")
		squad.erase("facing")
		squad.aboard = info.carrier
	else:
		squad.erase("aboard")
		squad.merge({"pos":dest,"left":info.left,"facing":info.facing},true)
		occupied[dest] = info.rider
	events.append({"revision":revision+1,"rules":rules_revision(),"kind":kind,
		"turn":turn,"team":team,"id":info.rider,"pos":dest})
	if kind=="exit":
		active = info.rider
	else:
		_advance_turn()
	return ""

func recovery_error(id: int) -> String:
	if economy.is_empty() or active!=-1 or not can_act(id):
		return "Recovery unavailable"
	if recovery.jobs.has(id):
		return "Already recovering"
	var u := units[id]
	if u.hp>=config.roster[reserves.types[id]].hp:
		return "Full health"
	if not Recovery.controlled(terrain,economy.control,u.pos,team):
		return "Spawn not controlled"
	return ""

func recovery_quote(id: int) -> Dictionary:
	return Recovery.quote(config.roster[reserves.types[id]],terrain.preset.recovery,units[id].hp,
		recovery.jobs.get(id,{}).get("restored",0))

## Use the same eligibility check on a planning board and at commit. A
## concealed occupant is only consulted on the authority, after public checks.
func purchase_error(index: int,spawn: int,cargo: int = -1) -> String:
	if economy.is_empty() or active!=-1 or index<0 or index>=config.roster.size() or spawn not in [0,1]:
		return "Purchase unavailable"
	var zone := terrain.income.keys().find(terrain.homes[spawn])
	if zone<0 or economy.control[zone]!=team:
		return "Spawn not controlled"
	if reserves.available(units,team,index).is_empty():
		return "Out of stock"
	var spec: Dictionary = config.roster[index]
	var total := int(spec.price)
	if cargo!=-1:
		if cargo<0 or cargo>=config.roster.size() or spec.code!="IFV" or config.roster[cargo].vehicle:
			return "Invalid passenger"
		if reserves.available(units,team,cargo).is_empty():
			return "Out of stock"
		total += int(config.roster[cargo].price)
	if not sandbox and economy.credits<total:
		return "Insufficient credits"
	var p := terrain.spawns[spawn]
	if occupied.has(p) or terrain.entry_error(p,spec.mobility)!="":
		return "Spawn unavailable"
	return ""

func _purchase(index: int,spawn: int,cargo: int) -> void:
	var id := reserves.available(units,team,index)[0]
	var unit: Dictionary = config.roster[index].duplicate(true)
	var p := terrain.spawns[spawn]
	unit.merge({"team":team,"pos":p,"left":int(unit.mp),"facing":terrain.inward(spawn)})
	units[id] = unit
	occupied[p] = id
	if not sandbox:
		territory.credits[team] -= int(unit.price)
	territory.relocated(id,turn)
	if cargo>=0:
		var rider := reserves.available(units,team,cargo)[0]
		var squad: Dictionary = config.roster[cargo].duplicate(true)
		squad.merge({"team":team,"aboard":id})
		units[rider] = squad
		if not sandbox:
			territory.credits[team] -= int(squad.price)
	active = id
	_record("purchased",[id])

## Validate ownership and route structure without consulting occupancy.
func order_error(command: Dictionary) -> String:
	if not command.get("revision") is int or not command.get("team") is int or not command.get("kind") is String:
		return "Invalid order"
	if command.revision != revision or command.team != team:
		return "Stale order"
	if command.kind=="purchase":
		if command.has("cargo") and (not command.cargo is int or command.cargo<0):
			return "Invalid passenger"
		if command.size()!=5+int(command.has("rules"))+int(command.has("cargo")) \
				or not command.get("index") is int or not command.get("spawn") is int \
				or command.get("rules",rules_revision())!=rules_revision():
			return "Invalid order"
		return purchase_error(command.index,command.spawn,command.get("cargo",-1))
	if not command.get("id",-1) is int:
		return "Invalid unit"
	var id: int = command.get("id",-1)
	if command.kind != "end" and not can_act(id):
		return "Unit unavailable"
	if command.kind=="recover":
		if command.size()!=4+int(command.has("rules")) or not command.get("rules",rules_revision()) is int \
				or command.get("rules",rules_revision())!=rules_revision():
			return "Invalid order"
		return recovery_error(id)
	if command.kind in TRANSPORT:
		if not command.get("dest") is Vector2i or command.size()!=5+int(command.has("rules")) \
				or command.get("rules",rules_revision())!=rules_revision():
			return "Invalid order"
	if command.kind == "move":
		if not command.get("path") is Array or not command.get("reverse") is bool:
			return "Invalid route"
		for point: Variant in command.path:
			if not point is Vector2i:
				return "Invalid route"
	return ""

## All committed changes pass through this revision-checked command boundary.
func submit(command: Dictionary) -> String:
	var error := order_error(command)
	if error != "":
		return error
	var id: int = command.get("id",-1)
	match command.kind:
		"board","unload","exit":
			error = _transport(command.kind,id,command.dest)
			if error!="":
				return error
		"purchase":
			_purchase(command.index,command.spawn,command.get("cargo",-1))
		"recover":
			recovery.start(id,turn,units[id].hp)
			_advance_turn()
		"end":
			_advance_turn()
		"move":
			var check := preview(id,command.path,command.reverse)
			if check.error != "":
				return check.error
			var u := units[id]
			occupied.erase(u.pos)
			active = id
			for i in range(command.path.size()):
				u.facing = check.facings[i]
				u.pos = command.path[i]
				u.left = check.balances[i]
				_record("step",[id])
			occupied[u.pos] = id
			if territory:
				territory.relocated(id,turn)
		"swap":
			if not command.get("ally") is int:
				return "Invalid ally"
			var ally: int = command.ally
			var prices := swap_preview(id,ally)
			if prices.error != "":
				return prices.error
			var a: Vector2i = units[id].pos
			var b: Vector2i = units[ally].pos
			units[id].left -= prices.first
			units[ally].left -= prices.second
			units[id].pos = b
			units[ally].pos = a
			occupied[a] = ally
			occupied[b] = id
			if territory:
				territory.relocated(id,turn)
				territory.relocated(ally,turn)
			active = id
			_record("swapped",[id,ally])
		"face":
			if not command.get("facing") is int:
				return "Invalid direction"
			var side: int = command.facing
			if side < 0 or side > 5:
				return "Invalid direction"
			var price := turn_price(id,side)
			if price <= 0 or price > units[id].left:
				return "Invalid rotation"
			units[id].facing = side
			units[id].left -= price
			active = id
			_record("turned",[id])
		_:
			return "Unknown order"
	_accept(command)
	return ""

func _accept(command: Dictionary) -> void:
	if territory:
		economy = territory.summary(units,turn,team)
		var payer: int = command.team if team!=command.team else -1
		recovery.interrupt(command)
		recovery.resolve(terrain,reserves,config.roster,units,economy.control,payer,turn-1,
			territory.credits[payer] if payer>=0 else 0)
		if payer>=0:
			territory.credits[payer] -= recovery.spent
			for id: int in recovery.payments:
				units[id].hp = recovery.payments[id].remaining
	var accepted := command.duplicate(true)
	accepted.rules = rules_revision()
	orders.append(accepted)
	revision += 1

## One additional slot of every type per friendly activation, whether or
## not a purchase occurred. Slot layout cannot signal a hidden purchase.
func extend_test_slots(side: int) -> void:
	for i in config.roster.size():
		var code: String = config.roster[i].code
		if code=="CMD" and territory:
			territory._ready_after[units.size()] = 0
		reserves.add_test_slot(side,i)
		units.append({"team":side,"code":code})

func clock_settings() -> Dictionary:
	return terrain.preset.clock.merged({"seconds":0},true) if sandbox else terrain.preset.clock
