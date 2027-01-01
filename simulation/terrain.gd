extends RefCounted

## Public static map, shared by local play, host authority and seat previews.
## The editable fixture uses axial [q,r] coordinates for terrain and edges.
const Layout := preload("res://simulation/map_layout.gd")
const ROAD := 1
const CLIFF := 2
const LEVELS := ["Valley","Plains","Hills","Highlands","Mountains"]
const GROUND := {"open":"Open ground","forest":"Light forest","rock":"Rocky ground",
	"river":"River","bridge":"Bridge","ford":"Infantry ford","buildings":"Buildings"}
enum Obstacle { CLEAR, LIGHT, DENSE, GROUND }

class Cell:
	var ground := "open"
	var level := 1
	var dense := false
	var tower := false
	var style := 0
	var road := false
	var zone := ""
	var spawn := -1
	var deployment := -1

	func paint(patch: Dictionary) -> void:
		ground = patch.ground
		tower = ground=="buildings" and patch.get("tower",false)
		level = int(patch.level)
		dense = ground=="forest" and patch.get("dense",false)

	func screens() -> bool:
		return ground in ["forest","buildings"]

	func water() -> bool:
		return ground in ["river","bridge","ford"]

var cells: Dictionary[Vector2i,Cell] = {}
var edges: Dictionary[Vector4i,int] = {}
var income: Dictionary[String,int] = {}
var spawns: Array[Vector2i] = [Vector2i.ZERO,Vector2i.ZERO]
var homes: Array[String] = ["",""]
var preset: Dictionary

## The study staggers odd rows away from the equator in opposite
## directions. Every cell, including the outermost columns, has a twin.
func row_shift(r: int) -> int:
	return ceili(r/2.0) if r>0 and preset.has("north") else floori(r/2.0)

func _init(data: Dictionary, width: int, height: int) -> void:
	preset = data
	if data.has("workshop"):
		_workshop(data.workshop)
		return
	for y in range(height):
		var r := y - floori(height/2.0)
		var prev := Vector2i.ZERO
		for x in range(width):
			var p := Vector2i(x - floori(width/2.0) - row_shift(r),r)
			cells[p] = Cell.new()
			if preset.has("tiles"):
				cells[p].paint(preset.palette[preset.tiles[y][x]])
			elif preset.has("north"):
				var row: String = preset.north[y if r<=0 else height-1-y]
				cells[p].paint(preset.palette[row[x if r<=0 else width-1-x]])
			if preset.center_road and r == 0 and x > 0:
				_connect(prev,p,ROAD)
			prev = p
	if preset.has("starts"):
		for zone: Dictionary in preset.zones:
			_zone(zone.name,zone,1)
		for side in 2:
			_start(side,preset.starts[side].runs,preset.starts[side].spawn,1)
	# Three Crossings mirrors the northern half around the axial origin.
	for signum: int in ([1,-1] if preset.mirror else [1]):
		if preset.has("zones") and not preset.has("starts"):
			var side := int(signum<0)
			for area: Dictionary in preset.zones:
				_zone(area.names[side],area,signum)
			_start(side,preset.deployment,preset.spawn,signum)
		for patch: Dictionary in preset.patches:
			for coords: Array in patch.hexes:
				var p := Vector2i(int(coords[0]),int(coords[1]))*signum
				if cells.has(p):
					cells[p].paint(patch)
		_chains(preset.roads,ROAD,signum)
		_chains(preset.cliffs,CLIFF,signum)

## Compiled from a validated, data-only editor document. Store each road
## once so the same link is used for movement and rendering in both directions.
func _workshop(raw: Dictionary) -> void:
	var layout := Layout.new()
	layout.width = raw.width
	layout.height = raw.height
	layout.base = raw.base
	layout.tiles = PackedInt32Array(raw.tiles)
	for zone: Array in raw.zones:
		income[zone[0]] = zone[1]
	for i in layout.width*layout.height:
		var p := layout.point(i)
		var tile := Cell.new()
		cells[p] = tile
		var kind := layout.read(i,Layout.KIND)
		tile.ground = Layout.GROUND[kind]
		tile.dense = kind==Layout.DENSE
		tile.tower = kind==Layout.TOWER
		tile.level = layout.read(i,Layout.HEIGHT)
		tile.style = layout.read(i,Layout.STYLE)
		var sector := layout.read(i,Layout.ZONE)
		if sector>=0:
			tile.zone = raw.zones[sector][0]
		tile.deployment = layout.read(i,Layout.DEPLOY)
		if tile.deployment>=0 and preset.get("swap_starts",false):
			tile.deployment = 1-tile.deployment
	for side in 2:
		var p := layout.point(raw.spawns[side])
		_start(side,[],[p.x,p.y],1)
	for i in layout.width*layout.height:
		var roads := layout.read(i,Layout.ROAD)
		var cliffs := layout.read(i,Layout.CLIFF)
		if not (roads|cliffs):
			continue
		var p := layout.point(i)
		for d in 3:
			if roads&(1<<d):
				_connect(p,p+Layout.DIR[d],ROAD)
			if cliffs&(1<<d):
				_connect(p,p+Layout.DIR[d],CLIFF)

## Public geography only. The runs are [row, first q, last q] inclusive.
func _zone(title: String,area: Dictionary,signum: int) -> void:
	income[title] = int(area.income)
	for run: Array in area.runs:
		for q in range(int(run[1]),int(run[2])+1):
			cells[Vector2i(q,int(run[0]))*signum].zone = title

func _start(side: int,runs: Array,point: Array,signum: int) -> void:
	# Colors and player identities stay fixed. Only the two home assignments move.
	if preset.get("swap_starts",false):
		side = 1-side
	for run: Array in runs:
		for q in range(int(run[1]),int(run[2])+1):
			cells[Vector2i(q,int(run[0]))*signum].deployment = side
	spawns[side] = Vector2i(int(point[0]),int(point[1]))*signum
	var spawn := cells[spawns[side]]
	spawn.spawn = side
	homes[side] = spawn.zone

## Face toward the center from the actual spawn, even after capture.
func inward(side: int) -> int:
	if income.is_empty():
		return side*3
	return 3 if spawns[side].x*2+spawns[side].y>0 else 0

static func key(a: Vector2i,b: Vector2i) -> Vector4i:
	return Vector4i(a.x,a.y,b.x,b.y) if a < b else Vector4i(b.x,b.y,a.x,a.y)

func _connect(a: Vector2i,b: Vector2i,flag: int) -> void:
	var edge := key(a,b)
	edges[edge] = edges.get(edge,0) | flag
	if flag == ROAD:
		cells[a].road = true
		cells[b].road = true

func _chains(chains: Array, flag: int, signum: int) -> void:
	for chain: Array in chains:
		var previous := Vector2i.ZERO
		for i in range(chain.size()):
			var coords: Array = chain[i]
			var p := Vector2i(int(coords[0]),int(coords[1]))*signum
			if i > 0 and cells.has(previous) and cells.has(p):
				var d := p-previous
				if d == Vector2i.ZERO or maxi(maxi(absi(d.x),absi(d.y)),absi(d.x+d.y)) != 1:
					push_error("Terrain links must join adjacent cells")
				else:
					_connect(previous,p,flag)
			previous = p

func flags(a: Vector2i,b: Vector2i) -> int:
	return edges.get(key(a,b),0)

func entry_error(p: Vector2i,mobility: String) -> String:
	var ground := cells[p].ground
	if ground=="river":
		return "River blocks movement"
	if ground=="ford" and mobility!="foot":
		return "Infantry only at ford"
	return ""

## Bridges only connect along their painted road edges. Check the source
## as well as the destination, including reverse travel and either swap leg.
func crossing_error(a: Vector2i,b: Vector2i,mobility: String) -> String:
	var edge := flags(a,b)
	if edge & CLIFF:
		return "Cliff blocks movement"
	var error := entry_error(b,mobility)
	if error!="":
		return error
	if cells[a].ground=="bridge" or cells[b].ground=="bridge":
		if (edge & ROAD)==0:
			return "Use the bridge road"
	return entry_error(a,mobility)

func describe(p: Vector2i) -> String:
	var cell := cells[p]
	var ground: String = "Dense forest" if cell.dense else GROUND[cell.ground]
	if cell.tower:
		ground = "Tower (+%d infantry)" % int(preset.sight.tower_levels)
	var detail := "%s%s   /   %s %d" % [ground," + road" if cell.road else "",LEVELS[cell.level],cell.level]
	if cell.zone!="":
		detail += "   /   "+cell.zone+(" spawn" if cell.spawn>=0 else " zone")
	return detail

static func distance(a: Vector2i,b: Vector2i) -> int:
	var d := a-b
	return maxi(maxi(absi(d.x),absi(d.y)), absi(d.x+d.y))

## Exact center-to-center sight over public ground. A span belongs to two
## cells only when the line follows their shared edge for a positive length.
class Span:
	var hexes: Array[Vector2i] = []
	var enter: int
	var leave: int
	var level: int
	var blocked := false
	var canopy := 0.0
	var forest_hex: Vector2i
	var obstacle := Obstacle.CLEAR

class Trace:
	var start: Vector2i
	var finish: Vector2i
	var ticks: int
	var eye: float
	var target_eye: float
	var spans: Array[Span] = []
	var first_block: Span
	var hit_fraction := 1.0 # Display only, after resolving obstruction.
	var budget := -1 # No observer range limit.
	var cost := 0
	var light_extra := 0
	var dense_count := 0
	var over_canopy := 0

	func visible() -> bool:
		return first_block == null and (budget < 0 or cost <= budget)

static func _axes(p: Vector2i) -> Vector3i:
	return Vector3i(2*p.x+p.y,p.x+2*p.y,p.x-p.y)

## In these coordinates the hex is the intersection of three strips
## [-1,1] about its center. All boundary times are integer ticks.
@warning_ignore("integer_division")
static func _clip(offset: Vector3i, travel: Vector3i, ticks: int) -> Vector2i:
	var enter := 0
	var leave := ticks
	for axis in range(3):
		var speed := travel[axis]
		if speed == 0:
			if absi(offset[axis]) > 1:
				return Vector2i.ZERO
			continue
		var step := ticks/absi(speed)
		var middle := offset[axis]*signi(speed)*step
		enter = maxi(enter,middle-step)
		leave = mini(leave,middle+step)
		if enter >= leave:
			return Vector2i.ZERO # A single corner touch has no depth.
	return Vector2i(enter,leave)

## Only relative hex crossings are cached. Heights, trees and observer
## settings are read anew, even when two positions reuse the same ray.
class Crossing:
	var enter: int
	var leave: int
	var offsets: Array[Vector2i] = []

class Ray:
	var ticks: int
	var parts: Array[Crossing] = []

var _rays: Dictionary[Vector2i,Ray] = {}

func _geometry(delta: Vector2i,cache: bool = false) -> Ray:
	if _rays.has(delta):
		return _rays[delta]
	var path := Ray.new()
	var travel := _axes(delta)
	path.ticks = maxi(1,absi(travel.x))*maxi(1,absi(travel.y))*maxi(1,absi(travel.z))
	var intervals: Dictionary[Vector2i,Crossing] = {}
	# Walk the longer axial coordinate. At each integer column the other
	# coordinate can differ by at most 2/3 + 2/3 from the line. Rounding
	# only chooses candidates. Clipping alone decides membership and ties.
	var count := maxi(absi(delta.x),absi(delta.y))
	var across := Vector2i.DOWN if absi(delta.x)>=absi(delta.y) else Vector2i.RIGHT
	for i in range(count+1):
		var at := Vector2i((Vector2(delta)*i/maxi(1,count)).round())
		for side in range(-1,2):
			var offset := at+side*across
			var interval := _clip(_axes(offset),travel,path.ticks)
			if interval == Vector2i.ZERO:
				continue
			if not intervals.has(interval):
				var crossing := Crossing.new()
				crossing.enter = interval.x
				crossing.leave = interval.y
				path.parts.append(crossing)
				intervals[interval] = crossing
			var part := intervals[interval]
			part.offsets.append(offset)
			if part.offsets.size() == 2:
				part.offsets.sort() # Same edge label in both directions.
	path.parts.sort_custom(func(x: Crossing,y: Crossing) -> bool: return x.enter < y.enter)
	if cache:
		_rays[delta] = path
	return path

func prepare_vision(max_base: int) -> void:
	# Twice the board radius bounds the useful cache for large presets.
	var radius := max_base+(LEVELS.size()-2)*int(preset.sight.bonus_per_level)
	var diameter := 0
	for p: Vector2i in cells:
		diameter = maxi(diameter,2*distance(Vector2i.ZERO,p))
	radius = mini(radius,diameter)
	for q in range(-radius,radius+1):
		for r in range(maxi(-radius,-radius-q),mini(radius,radius-q)+1):
			_geometry(Vector2i(q,r),true)

func concealment(p: Vector2i,tuning: Dictionary) -> int:
	var cell := cells[p]
	if not cell.screens():
		return 0
	var amount := int(tuning.buildings if cell.ground=="buildings" else tuning.dense if cell.dense else tuning.light)
	return maxi(0,amount-int(tuning.road_reduction)) if cell.road else amount

## Quiet detection budget shared with the public observer profile. The
## authority alone applies any temporary firing signature for a real unit.
func detection_limit(p: Vector2i,tuning: Dictionary,optics: int,stealth: int) -> int:
	return int(tuning.base)+optics-stealth-concealment(p,tuning)

func cover(p: Vector2i,vehicle: bool) -> int:
	var cell := cells[p]
	var rates: Dictionary = preset.cover
	var table: Dictionary = rates.vehicle if vehicle else rates.infantry
	var amount := int(table.get("dense" if cell.dense else cell.ground,0))
	return maxi(0,amount-int(rates.road_reduction)) if cell.road else amount

## Roofs affect sight and fire endpoints only. Movement and cover use the street.
func elevation(p: Vector2i,foot: bool = false) -> int:
	var cell := cells[p]
	return cell.level+(int(preset.sight.tower_levels) if foot and cell.tower else 0)

func sightline(a: Vector2i,b: Vector2i,base_vision: int = -1,foot: bool = false,target_foot: bool = false) -> Trace:
	return _trace(a,b,base_vision,base_vision>=0,foot,target_foot)

## Direct fire checks ridges and dense canopy. A spotter can supply
## detection beyond the shooter's vision, so range belongs to the gun.
func firing_line(a: Vector2i,b: Vector2i,foot: bool = false,target_foot: bool = false) -> Trace:
	return _trace(a,b,-1,true,foot,target_foot)

func _trace(a: Vector2i,b: Vector2i,base_vision: int,forest: bool,foot: bool,target_foot: bool) -> Trace:
	if not cells.has(a) or not cells.has(b):
		return null
	var trace := Trace.new()
	trace.start = a
	trace.finish = b
	if base_vision >= 0:
		trace.budget = vision_range(a,base_vision,foot)
	_scan(a,b,trace.budget,trace,forest,foot,target_foot)
	return trace

static func _obstacle(cell: Cell,ray: int,ticks: int,canopy: int) -> Obstacle:
	var ground := cell.level*100
	if ray <= ground*ticks:
		return Obstacle.GROUND
	if cell.screens() and canopy > 0 and ray <= (ground+canopy)*ticks:
		return Obstacle.DENSE if cell.dense or cell.ground=="buildings" else Obstacle.LIGHT
	return Obstacle.CLEAR

## Use the same scan for the range overlay and detailed profile. Only
## the inspector needs a full list of spans beyond the first obstruction.
func _scan(a: Vector2i,b: Vector2i,budget: int,trace: Trace = null,forest: bool = true,foot: bool = false,
		target_foot: bool = false,altitude: int = -1) -> bool:
	var path := _geometry(b-a)
	var both := bool(preset.sight.edge_requires_both)
	var eye := roundi(float(preset.sight.eye_height)*100)
	var canopy := roundi(float(preset.sight.canopy_height)*100) if forest else 0
	var start := elevation(a,foot)
	var finish := elevation(b,target_foot)
	var origin := start*100+eye
	# Airborne targets supply their absolute height in hundredths of a level.
	var slope := altitude-origin if altitude>=0 else (finish-start)*100
	var steps := distance(a,b)
	var extra := 0
	var dense := 0
	if trace:
		trace.eye = eye/100.0+start-cells[a].level
		trace.target_eye = eye/100.0+finish-cells[b].level
		trace.ticks = path.ticks
	for crossing in path.parts:
		var endpoint := crossing.enter==0 or crossing.leave==path.ticks
		if endpoint and not trace:
			continue
		# Compare the lowest ray height over each span in hundredths of a
		# level. A corner has no depth, but grazing a surface counts.
		var low := crossing.enter if slope >= 0 else crossing.leave
		var ray := origin*path.ticks+slope*low
		var p := a+crossing.offsets[0]
		var other := a+crossing.offsets[1] if crossing.offsets.size()==2 else p
		if not cells.has(p):
			# A ray between staggered edge cells can briefly leave the
			# board. Keep the full distance, but there is no terrain here.
			if not cells.has(other):
				continue
			p = other
		if not cells.has(other):
			other = p
		var effect := Obstacle.CLEAR if endpoint else _obstacle(cells[p],ray,path.ticks,canopy)
		var chosen := p
		var level := cells[p].level
		if p != other:
			# A high bank beside trees leaves only the forest side open.
			var second := _obstacle(cells[other],ray,path.ticks,canopy)
			if (second < effect if both else second > effect):
				effect = second
				chosen = other
			level = mini(level,cells[other].level) if both else maxi(level,cells[other].level)
		var blocked := effect==Obstacle.GROUND
		if effect==Obstacle.LIGHT:
			extra += int(preset.sight.light_cost)
		elif effect==Obstacle.DENSE:
			dense += 1
			blocked = dense >= int(preset.sight.dense_depth)
		if not trace:
			if blocked or steps+extra>budget:
				return false
			continue
		var part := Span.new()
		part.enter = crossing.enter
		part.leave = crossing.leave
		part.hexes.append(p)
		if p != other:
			part.hexes.append(other)
		part.level = level
		part.obstacle = effect
		part.blocked = blocked
		trace.spans.append(part)
		if canopy>0 and cells[chosen].screens():
			part.canopy = cells[chosen].level+canopy/100.0
			part.forest_hex = chosen
			if not endpoint and effect==Obstacle.CLEAR:
				trace.over_canopy += 1
		if blocked and trace.first_block == null:
			trace.first_block = part
			trace.hit_fraction = float(part.enter)/path.ticks
			if slope < 0:
				var surface := level*100 if effect==Obstacle.GROUND else cells[chosen].level*100+canopy
				trace.hit_fraction = maxf(trace.hit_fraction,float(origin-surface)/(-slope))
	if trace:
		trace.light_extra = extra
		trace.dense_count = dense
		trace.cost = steps+extra
		return trace.visible()
	return true

func sees_shell(a: Vector2i,b: Vector2i,base: int,foot: bool,altitude: int) -> bool:
	var budget := vision_range(a,base,foot)
	return distance(a,b)<=budget and _scan(a,b,budget,null,true,foot,false,altitude)

func vision_range(p: Vector2i,base: int,foot: bool = false) -> int:
	return base + maxi(0,elevation(p,foot)-1)*int(preset.sight.bonus_per_level)

## Geometric vision from a proposed or current origin. No occupant data
## enters this calculation. A visible hex alone cannot establish contact.
func vision_from(p: Vector2i,base: int,foot: bool = false) -> Dictionary[Vector2i,bool]:
	var result: Dictionary[Vector2i,bool] = {}
	if not cells.has(p) or base < 0:
		return result
	var limit := vision_range(p,base,foot)
	for dest: Vector2i in cells:
		if distance(p,dest)<=limit and _scan(p,dest,limit,null,true,foot):
			result[dest] = true
	return result
