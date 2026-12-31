extends RefCounted

## Axial coordinates. Direction zero is east. Positive r runs toward the bottom.
const DIR := [Vector2i(1,0), Vector2i(0,1), Vector2i(-1,1), Vector2i(-1,0), Vector2i(0,-1), Vector2i(1,-1)]
const NONE := Vector2i(-9999,-9999)
const Terrain := preload("res://simulation/terrain.gd")
const Reserves := preload("res://simulation/reserves.gd")
const Deck := Reserves.Deck
const Territory := preload("res://simulation/territory.gd")
const BASE_DATA := "res://data/drill.json"
const CROSSINGS_DATA := "res://data/three_crossings.json"
const BLOCKED := -1
var config: Dictionary
var terrain: Terrain
var reserves: Reserves
var territory: Territory
var economy: Dictionary = {}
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
var width: int
var height: int
var occupied: Dictionary = {}

## Keep the small Ridge Pass scenario as the default simulation fixture.
## The playable scene selects its map once, before creating any boards.
static func fixture(crossings: bool = false) -> Dictionary:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(BASE_DATA))
	if crossings:
		var layout: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(CROSSINGS_DATA))
		data.columns = layout.size
		data.rows = layout.size
		data.roster.append_array(data.reinforcements)
		for spec: Dictionary in data.roster:
			if not spec.get("reserve_only",false):
				spec.offset = layout.offsets[spec.code]
			spec.copies = int(layout.copies[spec.code])
		layout.erase("offsets")
		data.terrain.merge(layout,true)
	data.erase("reinforcements")
	return data

func _init(settings: Dictionary = {}, deploy: bool = true, picks: Array = [],armies: Array = [],first: int = 0) -> void:
	config = settings if not settings.is_empty() else fixture()
	width = maxi(15, int(config.columns))
	height = maxi(11, int(config.rows))
	terrain = Terrain.new(config.terrain,width,height)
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
			u.merge({"pos":p, "team":side, "facing":side*3, "left":int(u.mp)})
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

## Use the same eligibility check on a planning board and at commit. A
## concealed occupant is only consulted on the authority, after public checks.
func purchase_error(index: int,spawn: int) -> String:
	if economy.is_empty() or active!=-1 or index<0 or index>=config.roster.size() or spawn not in [0,1]:
		return "Purchase unavailable"
	var zone := terrain.income.keys().find(terrain.homes[spawn])
	if zone<0 or economy.control[zone]!=team:
		return "Spawn not controlled"
	if reserves.available(units,team,index).is_empty():
		return "Out of stock"
	var spec: Dictionary = config.roster[index]
	if economy.credits<int(spec.price):
		return "Insufficient credits"
	var p := terrain.spawns[spawn]
	if occupied.has(p) or terrain.entry_error(p,spec.mobility)!="":
		return "Spawn unavailable"
	return ""

func _purchase(index: int,spawn: int) -> void:
	var id := reserves.available(units,team,index)[0]
	var unit: Dictionary = config.roster[index].duplicate(true)
	var p := terrain.spawns[spawn]
	unit.merge({"team":team,"pos":p,"left":int(unit.mp),"facing":spawn*3})
	units[id] = unit
	occupied[p] = id
	territory.credits[team] -= int(unit.price)
	territory.relocated(id,turn)
	active = id
	_record("purchased",[id])

## Validate ownership and route structure without consulting occupancy.
func order_error(command: Dictionary) -> String:
	if not command.get("revision") is int or not command.get("team") is int or not command.get("kind") is String:
		return "Invalid order"
	if command.revision != revision or command.team != team:
		return "Stale order"
	if command.kind=="purchase":
		if command.size()!=5+int(command.has("rules")) or not command.get("index") is int or not command.get("spawn") is int \
				or command.get("rules",rules_revision())!=rules_revision():
			return "Invalid order"
		return purchase_error(command.index,command.spawn)
	if not command.get("id",-1) is int:
		return "Invalid unit"
	var id: int = command.get("id",-1)
	if command.kind != "end" and not can_act(id):
		return "Unit unavailable"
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
		"purchase":
			_purchase(command.index,command.spawn)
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
	var accepted := command.duplicate(true)
	accepted.rules = rules_revision()
	orders.append(accepted)
	revision += 1
