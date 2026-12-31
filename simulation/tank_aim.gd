extends RefCounted

## Read-only direct fire inspection. Take current contacts from the planning
## board once, even when testing a proposed destination.
const Rules := preload("res://simulation/match.gd")
const Volley := preload("res://simulation/tank_volley.gd")
const Terrain := Rules.Terrain
enum Status { CLEAR, TOO_CLOSE, TOO_FAR, BLOCKED, TOO_HIGH, TOO_LOW, RELOADING, INFANTRY_ONLY }

class Check:
	var trace: Terrain.Trace
	var status := Status.CLEAR
	var distance: int
	var rise: int
	var angle: float # Display only.
	var contact := ""
	var volley: Volley

	func can_target() -> bool:
		return not contact.is_empty() and status==Status.CLEAR

var origin := Rules.NONE
var planned := false
var reloading := false
var contacts: Dictionary[Vector2i,Dictionary] = {}
var coverage: Dictionary[Vector2i,bool] = {}
var terrain: Terrain
var gun: Dictionary
var shooter: String
var min_range: int
var max_range: int
var _config: Dictionary
var _facing: int

static func armed(code: String) -> bool:
	return code in ["MBT","INF","REC","ATGM","SCT"]

static func available(board: Rules,id: int) -> bool:
	return board.can_act(id) and armed(board.units[id].code)

## Count whole friendly turns, including passes and other activations.
static func next_primary_turn(board: Rules,code: String) -> int:
	var profile: Dictionary = board.config.atgm.missile if code=="ATGM" else board.config.tank_gun
	return board.turn+2*(1+int(profile.cooldown))

func _init(board: Rules,id: int,route: Array = [],reverse: bool = false,ally: int = -1,turn: int = -1) -> void:
	if not available(board,id):
		return
	terrain = board.terrain
	_config = board.config
	gun = board.config.tank_gun
	shooter = board.units[id].code
	min_range = int(gun.min_range)
	max_range = int(gun.max_range)
	if shooter=="SCT":
		min_range = int(_config.suppressed_rifles.min_range)
		max_range = int(_config.suppressed_rifles.max_range)
	elif shooter=="ATGM":
		min_range = int(_config.atgm.rifles.min_range)
		max_range = int(_config.atgm.missile.max_range)
	elif shooter=="REC":
		min_range = int(gun.mg.min_range)
		max_range = int(gun.mg.max_range)
	elif shooter=="INF":
		var gear: Dictionary = _config.squad
		min_range = mini(gun.mg.min_range,mini(gear.rifles.min_range,gear.light_at.min_range))
		max_range = maxi(gun.mg.max_range,maxi(gear.rifles.max_range,gear.light_at.max_range))
	reloading = shooter in ["MBT","ATGM"] and board.turn<int(board.units[id].get("primary_ready",0))
	origin = board.units[id].pos
	_facing = board.units[id].facing
	if not route.is_empty():
		var plan := board.preview(id,route,reverse)
		if plan.error=="":
			origin = route.back()
			_facing = plan.facing
			planned = true
	elif ally>=0 and board.swap_preview(id,ally).error=="":
		origin = board.units[ally].pos
		planned = true
	elif turn>=0 and turn<6 and board.turn_price(id,turn)<=board.units[id].left:
		_facing = turn
		planned = true
	for p: Vector2i in terrain.cells:
		var distance := Rules.distance(origin,p)
		if distance>=min_range and distance<=max_range and p!=origin and inspect(p).status==Status.CLEAR:
			coverage[p] = true
	# Finish terrain coverage before attaching any observed targets.
	for unit in board.units:
		if unit.team!=board.team and unit.has("pos"):
			contacts[unit.pos] = {"code":unit.code,"hp":unit.hp,"facing":unit.facing,
				"vehicle":unit.vehicle,"armor":unit.get("armor",{})}

func _range_status(target: Vector2i,distance: int) -> Status:
	if distance<min_range:
		return Status.TOO_CLOSE
	if distance>max_range:
		return Status.TOO_FAR
	var vehicle: bool = contacts.has(target) and contacts[target].vehicle
	if shooter=="SCT" and vehicle:
		return Status.INFANTRY_ONLY
	if shooter=="ATGM" and distance<_config.atgm.missile.min_range:
		# Only infantry can be engaged with the close-range rifles.
		if distance>_config.atgm.rifles.max_range or vehicle:
			return Status.TOO_CLOSE
	return Status.CLEAR

## Terrain coverage includes rifle range, even when a spotted vehicle is too close.
func can_target_contact(target: Vector2i) -> bool:
	return contacts.has(target) and coverage.has(target) and _range_status(target,Rules.distance(origin,target))==Status.CLEAR

func inspect(target: Vector2i) -> Check:
	if origin==Rules.NONE or target==origin or not terrain.cells.has(target):
		return null
	var result := Check.new()
	result.trace = terrain.firing_line(origin,target)
	if contacts.has(target):
		result.contact = contacts[target].code
	result.distance = Rules.distance(origin,target)
	result.rise = terrain.cells[target].level-terrain.cells[origin].level
	# Range counts hex steps. Pitch uses the actual center-to-center run
	# on a regular axial grid. Square both sides to keep ties exact.
	var d := target-origin
	var spacing := int(gun.hex_spacing)
	var run_squared := (d.x*d.x+d.x*d.y+d.y*d.y)*spacing*spacing
	var height := result.rise*int(gun.level_height)
	var limit := int(gun.elevation_percent if height>=0 else gun.depression_percent)
	result.angle = rad_to_deg(atan2(height,sqrt(run_squared)))
	result.status = _range_status(target,result.distance)
	if result.status!=Status.CLEAR:
		return result
	if result.trace.first_block:
		result.status = Status.BLOCKED
	elif shooter=="MBT" and height*height*10000>run_squared*limit*limit:
		result.status = Status.TOO_HIGH if height>0 else Status.TOO_LOW
	elif reloading and shooter=="ATGM" and result.distance>=_config.atgm.missile.min_range:
		result.status = Status.RELOADING
	elif reloading and shooter=="MBT" and (result.distance<gun.mg.min_range or result.distance>gun.mg.max_range):
		result.status = Status.RELOADING
	if result.can_target():
		result.volley = Volley.new(_config,terrain,origin,_facing,target,contacts[target],reloading,shooter)
	return result
