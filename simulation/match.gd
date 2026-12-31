extends RefCounted

## Axial coordinates. Direction zero is east. Positive r runs toward the bottom.
const DIR := [Vector2i(1,0), Vector2i(0,1), Vector2i(-1,1), Vector2i(-1,0), Vector2i(0,-1), Vector2i(1,-1)]
const NONE := Vector2i(-9999,-9999)
const Terrain := preload("res://simulation/terrain.gd")
const BLOCKED := -1
var config: Dictionary
var terrain: Terrain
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

func _init(settings: Dictionary = {}, deploy: bool = true) -> void:
	config = settings if not settings.is_empty() else JSON.parse_string(FileAccess.get_file_as_string("res://data/drill.json"))
	width = maxi(15, int(config.columns))
	height = maxi(11, int(config.rows))
	terrain = Terrain.new(config.terrain,width,height)
	if not deploy:
		return
	for side in range(2):
		for spec: Dictionary in config.roster:
			var r := int(spec.offset[1])
			var p := Vector2i(int(spec.offset[0])-floori(r/2.0),r)
			if side == 1:
				p = -p
			var u := spec.duplicate(true)
			u.merge({"pos":p, "team":side, "facing":side*3, "left":int(u.mp)})
			occupied[p] = units.size()
			units.append(u)

func label(p: Vector2i) -> String:
	if not cells.has(p):
		return "—"
	var col := p.x + floori(p.y/2.0) + floori(width/2.0) + 1
	var letters := ""
	while col > 0:
		letters = String.chr(65+(col-1)%26) + letters
		col = floori((col-1)/26.0)
	return letters + str(p.y+floori(height/2.0)+1)

func can_act(id: int) -> bool:
	return id >= 0 and id < units.size() and units[id].team == team and (active == -1 or active == id)

func cost(id: int, a: Vector2i, b: Vector2i, reverse: bool) -> int:
	if not cells.has(a) or not cells.has(b) or distance(a,b) != 1:
		return BLOCKED
	var edge := terrain.flags(a,b)
	if edge & Terrain.CLIFF:
		return BLOCKED
	var points := int(config.road_cost)
	if (edge & Terrain.ROAD) == 0:
		var rates: Dictionary = terrain.preset.costs[units[id].mobility]
		var rise := maxi(0,terrain.cells[b].level-terrain.cells[a].level)
		points = int(rates[terrain.cells[b].ground])+rise*int(rates.uphill)
	return points + (int(config.reverse_extra) if reverse else 0)

func turn_price(id: int, facing: int) -> int:
	return 0 if units[id].facing == facing else int(config.turn_cost)

func swap_preview(id: int, ally: int) -> Dictionary:
	var result := {"error":"Swap unavailable","first":0,"second":0}
	if id == ally or not can_act(id) or ally < 0 or ally >= units.size() or units[ally].team != team:
		return result
	var a: Vector2i = units[id].pos
	var b: Vector2i = units[ally].pos
	if distance(a,b) != 1:
		return result
	var extra := int(config.get("swap_extra",2))
	var first := cost(id,a,b,false)
	var second := cost(ally,b,a,false)
	if first == BLOCKED or second == BLOCKED:
		result.error = "Cliff blocks movement"
		return result
	result.first = first+extra
	result.second = second+extra
	result.error = ""
	if result.first > units[id].left or result.second > units[ally].left:
		result.error = "Not enough MP to swap"
	return result

func _advance_turn() -> void:
	team = 1-team
	active = -1
	turn += 1
	for u in units:
		if u.team == team:
			u.left = int(u.mp)

static func distance(a: Vector2i,b: Vector2i) -> int:
	return Terrain.distance(a,b)

## Dijkstra for the range overlay, A* for a destination. Score ties favor fewer steps.
func search(id: int, rev: bool, goal: Vector2i = NONE) -> Dictionary:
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
	if goal == units[id].pos or not cells.has(goal):
		return route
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
		if not cells.has(b) or side < 0:
			result.error = "No connected route"
		elif step == BLOCKED:
			result.error = "Cliff blocks movement"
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

## Each revision identifies one accepted order. A swap is one atomic event.
func _record(kind: String, ids: Array[int]) -> void:
	var changes: Array[Dictionary] = []
	for id in ids:
		var u := units[id]
		changes.append({"id":id, "pos":u.pos, "facing":u.facing, "left":u.left})
	events.append({"revision":revision+1, "rules":RULES_REVISION, "kind":kind,
		"turn":turn, "team":team, "changes":changes})

## All committed changes pass through this revision-checked command boundary.
func submit(command: Dictionary) -> String:
	if not command.get("revision") is int or not command.get("team") is int or not command.get("kind") is String:
		return "Invalid order"
	if command.revision != revision or command.team != team:
		return "Stale order"
	if not command.get("id",-1) is int:
		return "Invalid unit"
	var id: int = command.get("id",-1)
	var action: String = command.kind
	if action != "end" and not can_act(id):
		return "Unit unavailable"
	match action:
		"end":
			_advance_turn()
			var refreshed: Array[int] = []
			for index in range(units.size()):
				if units[index].team == team:
					refreshed.append(index)
			_record("turn_started",refreshed)
		"move":
			if not command.get("path") is Array or not command.get("reverse") is bool:
				return "Invalid route"
			for point: Variant in command.path:
				if not point is Vector2i:
					return "Invalid route"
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
	var accepted := command.duplicate(true)
	accepted.rules = RULES_REVISION
	orders.append(accepted)
	revision += 1
	return ""
