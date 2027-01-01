extends RefCounted

## No occupant is required at the aim point. The same calculation can run
## against a seat's planning board or the host's complete board.
const Rules := preload("res://simulation/match.gd")
const Volley := preload("res://simulation/tank_volley.gd")
const MAX_RADIUS := 2
const MAX_HITS := 19
const MAX_RANGE := 400
const MAX_TRAIL := 2*MAX_RANGE+1
const MUZZLE_LEVELS := 2.6
const BREAK := 64
const BAND := 2 # Disclose broad height bands, never exact flight times or subhex offsets.
const MAX_BAND := 34 # Up to 4 levels of terrain + muzzle height + 60 levels of rise.

class Breakdown:
	var base: int
	var percent: int
	var cover: int
	var raw: float

## The optional breakdown is local presentation data, never a shot event.
static func damage(board: Rules,unit: Dictionary,radius: int,details: Breakdown = null) -> int:
	if radius<0 or radius>MAX_RADIUS:
		return 0
	var he: Dictionary = board.config.howitzer
	var percent := int(he.center if radius==0 else he.inner if radius==1 else he.outer)
	var base := Volley._base(he,he.penetration,int(unit.armor.top) if unit.vehicle else -1)
	var cover := board.terrain.cover(unit.pos,unit.vehicle)
	# Keep both percentage factors until the one per-victim rounding step.
	var scale := Volley.SCALE*100
	var points := base*percent*(Volley.SCALE-cover*int(he.cover_percent))
	if details:
		details.base = base
		details.percent = percent
		details.cover = cover
		details.raw = float(points)/scale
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

## Uniform horizontal travel and constant downward acceleration. The arc
## depends on the endpoints alone, never the relief under the shell.
static func rise(steps: int,t: float) -> float:
	return 4.0*sqrt(9.0*steps)*t*(1.0-t)

## Follow the same hex crossings as sight. At an exact edge take the first
## on-board cell in coordinate order. Only a defender needs height samples.
static func path(board: Rules,origin: Vector2i,dest: Vector2i,observer: int = -1,
		spotted: bool = false,sky: Array[int] = []) -> Array[Vector2i]:
	var trail: Array[Vector2i] = []
	var ray := board.terrain._geometry(dest-origin)
	var steps := Rules.distance(origin,dest)
	var gap := false
	for crossing in ray.parts:
		var p := Rules.NONE
		for offset in crossing.offsets:
			if board.cells.has(origin+offset):
				p = origin+offset
				break
		if observer>=0:
			if p==Rules.NONE or (p==origin and not spotted):
				gap = true
				continue
			# Check the actual altitude before rounding it for disclosure.
			# The landing cell always requires ground sight.
			var altitude := -1
			if p!=dest:
				var t := 0.0 if p==origin else (crossing.enter+crossing.leave)/(2.0*ray.ticks)
				var height := lerpf(board.cells[origin].level+MUZZLE_LEVELS,board.cells[dest].level,t)+rise(steps,t)
				altitude = roundi(height*100)
			if not observed(board,observer,p,altitude):
				gap = true
				continue
			var band := ceili(altitude/(100.0*BAND)) if altitude>=0 else 0
			sky.append(band|(BREAK if gap and not trail.is_empty() else 0))
			gap = false
		if p!=Rules.NONE:
			trail.append(p)
	return trail

static func observed(board: Rules,seat: int,p: Vector2i,altitude: int = -1) -> bool:
	for unit in board.units:
		if unit.team!=seat or not unit.has("pos"):
			continue
		if unit.pos==p or board.terrain.sees_shell(unit.pos,p,unit.vision,not unit.vehicle,altitude):
			return true
	return false
