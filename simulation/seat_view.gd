extends "res://simulation/match.gd"

## A planning board has no authority. Unknown slots carry only public type
## and side. Last sightings never enter the occupancy map.
var seat: int
var spotted := 0
var last_seen: Array[Dictionary] = []
var paused := false
var winner := -1
var impact: Dictionary = {}
var observed: Dictionary[String,bool] = {}

func can_act(id: int) -> bool:
	return winner<0 and team == seat and super.can_act(id)

func submit(_command: Dictionary) -> String:
	return "Preview only"

func load_contacts(snapshot: Dictionary) -> void:
	economy = snapshot.get("economy",{}).duplicate(true)
	team = snapshot.team
	turn = snapshot.turn
	active = snapshot.active
	revision = snapshot.revision
	paused = snapshot.paused
	winner = snapshot.get("winner",-1)
	if winner>=0 and snapshot.has("decks"):
		reserves.decks[1-seat] = snapshot.decks[1-seat].duplicate()
	impact = {}
	if snapshot.has("winner"):
		for event: Dictionary in snapshot.events:
			if event.kind in ["hit","shell"]:
				impact = event.duplicate()
	spotted = 0
	last_seen.clear()
	units.clear()
	occupied.clear()
	for id in range(snapshot.units.size()):
		var item: Dictionary = snapshot.units[id]
		var side := reserves.sides[id]
		var spec: Dictionary = config.roster[reserves.types[id]]
		var piece := {"team":side,"code":spec.code}
		if item.has("pos"):
			piece.merge(spec)
			piece.merge(item,true)
			occupied[item.pos] = id
			if side != seat:
				spotted += 1
		elif item.has("aboard"):
			piece.merge(spec)
			piece.merge(item,true)
		elif item.has("last"):
			last_seen.append({"code":spec.code,"pos":item.last,"age":item.age})
		elif item.get("hp")==0:
			piece.hp = 0
		units.append(piece)
