extends RefCounted

## Authoritative state. A planning board receives only its own summary.
const Terrain := preload("res://simulation/terrain.gd")
enum Owner { UNKNOWN = -2, NEUTRAL = -1, BLUE = 0, RED = 1, CONTESTED = 2 }
enum Phase { OUTSIDE, MOVED, WAITING, STATIONED }

var credits: Array[int] = [0,0]
var _map: Terrain
# The command counts after the end of this numbered turn. Zero means
# stationed at deployment. A turn is one player's activation.
var _ready_after: Dictionary[int,int] = {}

const Deck := preload("res://simulation/deck.gd")

static func opening(map: Terrain,roster: Array,cards: Array) -> int:
	return int(map.preset.budget)-Deck.opening_cost(roster,cards)

func _init(map: Terrain,units: Array[Dictionary],first: int) -> void:
	_map = map
	credits.fill(int(map.preset.budget))
	for id in units.size():
		var unit := units[id]
		if unit.has("pos") or unit.has("aboard"):
			credits[unit.team] -= int(unit.price)
		if unit.code=="CMD":
			var home: bool = unit.has("pos") and map.cells[unit.pos].zone==map.homes[unit.team]
			_ready_after[id] = 0 if home else 3+int(unit.team!=first)

func relocated(id: int,turn: int) -> void:
	if _ready_after.has(id):
		_ready_after[id] = turn+2

func phase(id: int,unit: Dictionary,turn: int) -> Phase:
	if not unit.has("pos") or _map.cells[unit.pos].zone=="":
		return Phase.OUTSIDE
	if turn>_ready_after[id]:
		return Phase.STATIONED
	return Phase.MOVED if _ready_after[id]==turn+2 else Phase.WAITING

## Count all stationed commands. A filtered result names an enemy owner
## only if one of its contributing commands is a live contact in this zone.
func control(units: Array[Dictionary],turn: int,seat: int = -1,reports: Dictionary = {}) -> Array[int]:
	var zones := _map.income.keys()
	var counts: Array[Vector2i] = []
	var seen: Array[bool] = []
	var result: Array[int] = []
	counts.resize(zones.size())
	seen.resize(zones.size())
	for id: int in _ready_after:
		var unit := units[id]
		if phase(id,unit,turn)!=Phase.STATIONED:
			continue
		var i := zones.find(_map.cells[unit.pos].zone)
		counts[i][unit.team] += 1
		if unit.team!=seat and reports.get(id,{}).get("live",false):
			seen[i] = true
	for i in zones.size():
		var count := counts[i]
		var owner := Owner.NEUTRAL
		if count.x!=count.y:
			owner = Owner.BLUE if count.x>count.y else Owner.RED
		elif count.x>0:
			owner = Owner.CONTESTED
		if seat>=0 and owner!=seat and owner!=Owner.CONTESTED and not seen[i]:
			owner = Owner.UNKNOWN
		result.append(owner)
	return result

static func income(map: Terrain,owners: Array,seat: int) -> int:
	var amount := 0
	var rates := map.income.values()
	for i in owners.size():
		if owners[i]==seat:
			amount += rates[i]
	return amount

func pay(units: Array[Dictionary],turn: int,seat: int) -> void:
	# Resolve stationing at the boundary before crediting the outgoing side.
	credits[seat] += income(_map,control(units,turn+1),seat)

func summary(units: Array[Dictionary],turn: int,seat: int,fog: bool = false,reports: Dictionary = {}) -> Dictionary:
	var phases: Array[int] = []
	for id: int in _ready_after:
		if units[id].team==seat:
			phases.append(phase(id,units[id],turn))
	return {"credits":credits[seat],"phases":phases,"control":control(units,turn,seat if fog else -1,reports)}
