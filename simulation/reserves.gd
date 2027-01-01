extends RefCounted

## Public card capacities determine the slots, never the number of purchases.
## Keep the opening IDs, then allocate fixed groups for each side's reserves.
const Deck := preload("res://simulation/deck.gd")
var types: Array[int] = []
var sides: Array[int] = []
var commands: Array[Array] = [[],[]]
var opening: int
var decks: Array[Array] = [[],[]]
var _roster: Array
var sandbox := false

func _init(roster: Array) -> void:
	_roster = roster
	for initial: bool in [true,false]:
		for side in 2:
			for index in roster.size():
				var spec: Dictionary = roster[index]
				var deployed := int(not spec.get("reserve_only",false))
				var copies := int(spec.get("copies",1))
				if spec.has("copies"):
					copies *= Deck.LIMIT if spec.code=="CMD" else Deck.LIMIT-1
				var count := deployed if initial else copies-deployed
				if initial:
					opening += count
				for copy in count:
					if spec.code=="CMD":
						commands[side].append(types.size())
					types.append(index)
					sides.append(side)

func deployed(id: int) -> bool:
	return id<opening and _roster[types[id]].code in decks[sides[id]]

## A planning board knows only its own picks. Never use public slot
## capacity as evidence of available stock.
func available(units: Array,side: int,index: int) -> Array[int]:
	var spec: Dictionary = _roster[index]
	if sandbox:
		return unused(units,side,index)
	var stock := decks[side].count(spec.code)*int(spec.get("copies",1))
	return unused(units,side,index,stock)

## Full visibility can check the next public arrival ID without learning
## how many command cards the opponent actually chose.
func unused(units: Array,side: int,index: int,limit: int = -1) -> Array[int]:
	var ids: Array[int] = []
	for id in types.size():
		if limit==0:
			break
		if sides[id]!=side or types[id]!=index:
			continue
		limit -= 1
		if not units[id].has("pos") and not units[id].has("hp"):
			ids.append(id)
	return ids

func reset_test() -> void:
	sandbox = true
	types.clear()
	sides.clear()
	opening = 0
	for side in 2:
		commands[side].clear()
		decks[side] = Deck.catalogue(_roster)

func add_test_slot(side: int,index: int) -> void:
	if _roster[index].code=="CMD":
		commands[side].append(types.size())
	sides.append(side)
	types.append(index)

func copy_test_slots(source: RefCounted) -> void:
	reset_test()
	types = source.types.duplicate()
	sides = source.sides.duplicate()
	commands = source.commands.duplicate(true)
