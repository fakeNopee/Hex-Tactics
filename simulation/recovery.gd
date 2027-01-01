extends RefCounted

## Each job belongs to a surviving ground unit. Only the authority holds
## both queues. The network seats replay their own accepted orders.
const Terrain := preload("res://simulation/terrain.gd")
const Reserves := preload("res://simulation/reserves.gd")
var jobs: Dictionary[int,Dictionary] = {}
var payments: Dictionary[int,Dictionary] = {}
var spent := 0

static func controlled(map: Terrain,control: Array,p: Vector2i,side: int) -> bool:
	if not map.cells.has(p):
		return false
	var zone := map.cells[p].zone
	var index := map.income.keys().find(zone)
	return zone in map.homes and index>=0 and index<control.size() and control[index]==side

## Round cumulative cost half up once, including zero-cost installments.
static func total(spec: Dictionary,profile: Dictionary,restored: int) -> int:
	var denominator := int(spec.hp)*100
	@warning_ignore("integer_division")
	return (int(spec.price)*int(profile.percent)*restored+(denominator>>1))/denominator

static func quote(spec: Dictionary,profile: Dictionary,hp: int,restored: int) -> Dictionary:
	var gain := mini(int(profile.hp),int(spec.hp)-hp)
	return {"before":hp,"remaining":hp+gain,
		"cost":total(spec,profile,restored+gain)-total(spec,profile,restored)}

func start(id: int,turn: int,hp: int) -> void:
	jobs[id] = {"start":turn,"initial":hp,"restored":0,"paused":false}

func interrupt(command: Dictionary) -> void:
	# A route can finish on the same hex. Both participants in a swap move.
	match command.get("kind"):
		"move","board","attack","shell": jobs.erase(command.id)
		"swap":
			jobs.erase(command.id)
			jobs.erase(command.ally)

func _older(a: int,b: int) -> bool:
	return jobs[a].start<jobs[b].start if jobs[a].start!=jobs[b].start else a<b

## Check control after every accepted change. Only a turn boundary can
## pay. The caller supplies the outgoing side's funds after income.
func resolve(map: Terrain,slots: Reserves,roster: Array,units: Array,control: Array,
		payer: int,turn: int,credits: int) -> void:
	payments.clear()
	spent = 0
	var ids := jobs.keys()
	ids.sort_custom(_older)
	for id: int in ids:
		var job: Dictionary = jobs[id]
		var side := slots.sides[id]
		if not units[id].has("pos") or not controlled(map,control,units[id].pos,side):
			jobs.erase(id)
			continue
		if side!=payer or turn<=job.start:
			continue
		var spec: Dictionary = roster[slots.types[id]]
		var due := quote(spec,map.preset.recovery,job.initial+job.restored,job.restored)
		job.paused = due.cost>credits-spent
		if job.paused:
			continue
		spent += due.cost
		payments[id] = due
		job.restored += due.remaining-due.before
		if due.remaining==int(spec.hp):
			jobs.erase(id)
