extends "res://simulation/match.gd"

## One private planning board. Stable public slots also work for the first
## purchase after deployment, even if a type was never placed or was refunded.
enum Edit { BUY, MOVE, TURN, REFUND, UNDO, READY, UNREADY }
var formation: Dictionary = {}
var credits: int
var ready := false
var command: int
var setup_error := ""
var _history: Array[Dictionary] = []
var _home: Array[Vector2i] = []

func _init(settings: Dictionary,side: int,cards: Array) -> void:
	super(settings,false)
	team = side
	reserves.decks[side] = cards.duplicate()
	credits = int(terrain.preset.budget)
	setup_error = Deck.error(config.roster,cards)
	if not setup_error.is_empty():
		return
	command = Deck.catalogue(config.roster).find("CMD")
	for p: Vector2i in cells:
		if cells[p].deployment==team and cells[p].zone==terrain.homes[team] \
				and terrain.entry_error(p,config.roster[command].mobility)=="":
			_home.append(p)
	# A stable order independent of the opponent and of the initiative roll.
	_home.sort_custom(func(a: Vector2i,b: Vector2i) -> bool:
		var spawn := terrain.spawns[team]
		if a==spawn or b==spawn:
			return b==spawn and a!=spawn
		var da := distance(a,spawn)
		var db := distance(b,spawn)
		return da<db if da!=db else (a<b if team==0 else a>b))
	_install({})
	if _home.is_empty() or credits<command_cost() or stock(command)==0:
		setup_error = "No affordable home command position"

func command_cost() -> int:
	return int(config.roster[command].price)

func stock(index: int) -> int:
	return reserves.available(units,team,index).size()

func has_command() -> bool:
	for id: int in reserves.commands[team]:
		if formation.has(id) and formation[id].pos in _home:
			return true
	return false

func can_undo() -> bool:
	return not _history.is_empty()

func _install(next: Dictionary) -> void:
	formation = next
	occupied.clear()
	credits = int(terrain.preset.budget)
	units.clear()
	for id in reserves.types.size():
		var spec: Dictionary = config.roster[reserves.types[id]]
		var unit := {"team":reserves.sides[id],"code":spec.code}
		if formation.has(id):
			unit.merge(spec)
			unit.merge(formation[id])
			unit.left = int(spec.mp)
			if unit.has("pos"):
				occupied[unit.pos] = id
			credits -= int(spec.price)
		units.append(unit)

func _validate(next: Dictionary) -> String:
	var funds := int(terrain.preset.budget)
	var home_command := false
	var commands := 0
	var used := {}
	var loaded := {}
	for id: int in next:
		var index := reserves.types[id]
		var spec: Dictionary = config.roster[index]
		funds -= int(spec.price)
		if next[id].has("aboard"):
			var carrier: int = next[id].aboard
			if spec.vehicle or not next.has(carrier) or units[carrier].code!="IFV" or loaded.has(carrier):
				return "Invalid passenger"
			loaded[carrier] = true
			continue
		var p: Vector2i = next[id].pos
		if not cells.has(p) or cells[p].deployment!=team:
			return "Choose a highlighted deployment hex"
		if used.has(p):
			return "Hex already occupied"
		used[p] = true
		if terrain.entry_error(p,spec.mobility)!="":
			return "Impassable terrain"
		if index==command:
			commands += 1
			home_command = home_command or p in _home
	if funds<0:
		return "Insufficient credits"
	if not home_command:
		if funds<command_cost():
			return "Keep %d credits for a home command" % command_cost()
		if commands>=reserves.decks[team].count("CMD")*int(config.roster[command].copies):
			return "Keep a command for home"
		for p in _home:
			if not used.has(p):
				return ""
		return "Keep a home hex for a command"
	return ""

## Buying or moving infantry onto a friendly IFV loads it. Selecting the
## passenger again permits free reassignment before the formation locks.
func _placement(index: int,p: Vector2i,facing: int) -> Dictionary:
	var carrier: int = occupied.get(p,-1)
	if carrier>=0 and units[carrier].code=="IFV" and not config.roster[index].vehicle:
		return {"aboard":carrier}
	return {"pos":p,"facing":facing}

## BUY uses a roster index. Other unit edits use an owned slot. Preview
## and apply share the same checks, including undo and readiness.
func edit(kind: int,id: int = -1,p: Vector2i = NONE,commit: bool = true) -> String:
	if setup_error!="":
		return setup_error
	if kind not in [Edit.BUY,Edit.MOVE] and p!=NONE:
		return "Invalid deployment order"
	if kind in [Edit.READY,Edit.UNREADY,Edit.UNDO] and id!=-1:
		return "Invalid deployment order"
	if ready!=(kind==Edit.UNREADY):
		return "Check deployment readiness"
	if kind in [Edit.READY,Edit.UNREADY]:
		if not has_command():
			return "Place a command vehicle at home"
		if commit:
			ready = kind==Edit.READY
		return ""
	if kind==Edit.UNDO:
		if _history.is_empty():
			return "Nothing to undo"
		if commit:
			_install(_history.pop_back())
		return ""
	var next := formation.duplicate(true)
	if kind==Edit.BUY:
		if id<0 or id>=config.roster.size():
			return "Invalid card"
		var slots := reserves.available(units,team,id)
		if slots.is_empty():
			return "Out of stock"
		next[slots[0]] = _placement(id,p,terrain.inward(team))
	elif not next.has(id):
		return "Select a deployed unit"
	elif kind==Edit.MOVE:
		var place := _placement(reserves.types[id],p,next[id].get("facing",terrain.inward(team)))
		if place==next[id]:
			return "Already here"
		next[id] = place
	elif kind==Edit.TURN and next[id].has("pos"):
		next[id].facing = (next[id].facing+1)%6
	elif kind==Edit.REFUND:
		next.erase(passenger(id))
		next.erase(id)
	else:
		return "Invalid deployment order"
	var error := _validate(next)
	if error.is_empty() and commit:
		_history.append(formation)
		_install(next)
	return error

func expire() -> bool:
	if not has_command():
		for p in _home:
			if not occupied.has(p):
				if edit(Edit.BUY,command,p)!="":
					return false
				break
	ready = has_command()
	return ready

func submit(_order: Dictionary) -> String:
	return "Deployment in progress"
