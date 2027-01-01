extends RefCounted

## No occupant is required at the aim point. The same calculation can run
## against a seat's planning board or the host's complete board.
const Rules := preload("res://simulation/match.gd")
const Volley := preload("res://simulation/tank_volley.gd")
const MAX_RADIUS := 2
const MAX_HITS := 19
const MAX_RANGE := 32

static func damage(board: Rules,unit: Dictionary,radius: int) -> int:
	if radius<0 or radius>MAX_RADIUS:
		return 0
	var he: Dictionary = board.config.howitzer
	var percent := int(he.center if radius==0 else he.inner if radius==1 else he.outer)
	var base := Volley._base(he,he.penetration,int(unit.armor.top) if unit.vehicle else -1)
	var cover := board.terrain.cover(unit.pos,unit.vehicle)
	# Keep both percentage factors until the one per-victim rounding step.
	var scale := Volley.SCALE*100
	var points := base*percent*(Volley.SCALE-cover*int(he.cover_percent))
	return Volley.round_damage(points,scale,board.config.damage.rounding)

static func hits(board: Rules,dest: Vector2i) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for id in board.units.size():
		var unit := board.units[id]
		if not unit.has("pos"):
			continue
		var amount := damage(board,unit,Rules.distance(unit.pos,dest))
		if amount>0:
			result.append({"id":id,"pos":unit.pos,"before":int(unit.hp),"remaining":maxi(0,int(unit.hp)-amount)})
	# Report order must not encode private slot allocation or purchase order.
	result.sort_custom(func(a: Dictionary,b: Dictionary) -> bool: return a.pos<b.pos)
	return result

static func report(shot: Dictionary) -> Dictionary:
	return {"kind":"shell","turn":shot.turn,"pos":shot.pos,"hits":shot.hits.duplicate(true),
		"trail":shot.trail.duplicate()}

## Use the map's deterministic hex crossings, independently of obstacles.
## At an exact edge take the first on-board cell in coordinate order.
static func path(board: Rules,origin: Vector2i,dest: Vector2i) -> Array[Vector2i]:
	var trail: Array[Vector2i] = []
	for crossing in board.terrain._geometry(dest-origin).parts:
		for offset in crossing.offsets:
			if board.cells.has(origin+offset):
				trail.append(origin+offset)
				break
	return trail

static func observed(board: Rules,seat: int,p: Vector2i) -> bool:
	for unit in board.units:
		if unit.team!=seat or not unit.has("pos"):
			continue
		if unit.pos==p:
			return true
		if Rules.distance(unit.pos,p)<=board.terrain.vision_range(unit.pos,unit.vision,not unit.vehicle) \
				and board.terrain.sightline(unit.pos,p,unit.vision,not unit.vehicle).visible():
			return true
	return false
