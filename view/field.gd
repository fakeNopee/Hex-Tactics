extends Node3D
## Heights are presentation values. The simulation owns the logical map.
const Rules := preload("res://simulation/match.gd")
const Terrain := Rules.Terrain
const PAD := 0.74
const RISE := 0.42
# How far one level can move a pad toward the next row in plan view.
const MAX_SHIFT := 0.265
const COLORS := [Color("557f73"),Color("7d9061"),Color("9d9e64"),Color("ad976a"),Color("c9b894")]
const PICK_OFFSETS := [Vector2i.ZERO,Vector2i(1,0),Vector2i(0,1),Vector2i(-1,1),
	Vector2i(-1,0),Vector2i(0,-1),Vector2i(1,-1)]
const SQ := 1.73205080757
const TEAMS := [Color("46bbfa"),Color("fc7060")]
const NEUTRAL := Color("ffcd64")
var models: Array[Node3D] = []
var landscape := Node3D.new()
var scenery: Dictionary[int,Node3D] = {}
var mesh_builder: SurfaceTool
var rng := RandomNumberGenerator.new()
var map: Terrain
var faces := PackedVector3Array()
var collision: Dictionary[Vector2i,PackedVector3Array] = {}
var borders: Dictionary[String,PackedVector3Array] = {}

static func point(p: Vector2i) -> Vector3:
	return Vector3(SQ*(p.x+p.y*0.5),0,1.5*p.y)

# The projectile begins at the tip of the SPG barrel, in model space.
const GUN_MOUNT := Vector3(0.15,0.6,0)
const GUN_PITCH := deg_to_rad(32)
const GUN_TIP := 0.935

static func muzzle(facing: int) -> Vector3:
	var tip := GUN_MOUNT+Vector3.RIGHT.rotated(Vector3.BACK,GUN_PITCH)*GUN_TIP
	return tip.rotated(Vector3.UP,-facing*PI/3)

static func corner(index: int, radius: float = 1.0) -> Vector3:
	var angle := (index+0.5)*PI/3.0
	return radius*Vector3(cos(angle),0,sin(angle))

static func nearest(at: Vector3) -> Vector2i:
	var r := at.z/1.5
	var q := at.x/SQ-r*0.5
	var x := roundi(q)
	var y := roundi(r)
	var z := roundi(-q-r)
	if absf(x-q) > absf(y-r) and absf(x-q) > absf(z+q+r):
		x = -y-z
	elif absf(y-r) > absf(z+q+r):
		y = -x-z
	return Vector2i(x,y)

func triangle(a: Vector3,b: Vector3,c: Vector3,col: Color) -> void:
	# Roads, pads and seam triangles can be wound in either direction.
	# Give every upward surface a consistent flat normal for the sun.
	var normal := (c-a).cross(b-a).normalized()
	if normal.y < 0:
		normal = -normal
		var swap := b
		b = c
		c = swap
	mesh_builder.set_normal(normal)
	mesh_builder.set_color(col)
	mesh_builder.add_vertex(a)
	mesh_builder.add_vertex(b)
	mesh_builder.add_vertex(c)

func quad(a: Vector3,b: Vector3,c: Vector3,d: Vector3,col: Color) -> void:
	triangle(a,b,c,col)
	triangle(a,c,d,col)

func stripe(p: Vector3,w: float,d: float,col: Color,axis: Vector3 = Vector3.RIGHT) -> void:
	var a := axis*w/2
	var b := axis.cross(Vector3.UP)*d/2
	quad(p-a-b,p+a-b,p+a+b,p-a+b,col)

## Store just the terrain triangles for picking. Small accents and models
## don't change the hex under the cursor.
func surface(a: Vector3,b: Vector3,c: Vector3,col: Color) -> void:
	# Overlap pick triangles slightly so round-off at a shared seam cannot
	# leave a hole. The mesh itself still uses the exact vertices.
	var middle := (a+b+c)/3.0
	faces.append(a.lerp(middle,-0.0001))
	faces.append(b.lerp(middle,-0.0001))
	faces.append(c.lerp(middle,-0.0001))
	triangle(a,b,c,col)

func anchor(p: Vector2i, above: float = 0.0) -> Vector3:
	return landscape.transform * (_mesh_anchor(p)+Vector3.UP*RISE*above)

func _mesh_anchor(p: Vector2i) -> Vector3:
	var pos := point(p)
	if map.cells.has(p):
		pos.y = (map.cells[p].level-1)*RISE
	return pos

func set_tilt(degrees: float) -> void:
	# Keep the centers behind a three-level cliff accessible at shallow
	# angles. Scale the terrain only, leaving unit proportions unchanged.
	var angle := deg_to_rad(degrees)
	var factor := minf(1.0,MAX_SHIFT*sin(angle)/(RISE*maxf(0.001,cos(angle))))
	if is_equal_approx(landscape.scale.y,factor):
		return
	landscape.scale.y = factor
	for level: int in scenery:
		scenery[level].position.y = (level-1)*RISE*factor
	for model in models:
		model.position.y = anchor(nearest(model.position)).y

func pick(origin: Vector3, direction: Vector3) -> Vector2i:
	# Cached triangles stay in the original mesh space. The shift from the
	# middle height is at most 2*MAX_SHIFT, less than one hex apothem.
	var inverse := landscape.transform.affine_inverse()
	origin = inverse * origin
	direction = (inverse.basis * direction).normalized()
	var middle := origin-direction*((origin.y-RISE)/direction.y)
	origin = middle-direction*3.0
	var candidate := nearest(middle)
	var winner := Rules.NONE
	var best := -INF
	for offset: Vector2i in PICK_OFFSETS:
		var p := candidate+offset
		if not collision.has(p):
			continue
		# Intersect the flat pad analytically. All six top triangles meet
		# at its center, making triangle-only picking imprecise there.
		var center := _mesh_anchor(p)
		var top := origin-direction*((origin.y-center.y)/direction.y)
		if nearest((top-center)/(PAD+0.00001))==Vector2i.ZERO:
			if center.y > best+0.0001 or (absf(center.y-best)<0.0001 and p < winner):
				best = center.y
				winner = p
			continue
		var tris: PackedVector3Array = collision[p]
		for i in range(0,tris.size(),3):
			var hit: Variant = Geometry3D.ray_intersects_triangle(origin,direction,tris[i],tris[i+1],tris[i+2])
			if hit != null and (hit.y > best+0.0001 or (absf(hit.y-best)<0.0001 and p < winner)):
				best = hit.y
				winner = p
	return winner

func _base(p: Vector2i) -> Color:
	var cell := map.cells[p]
	var tint: Color = COLORS[cell.level]
	if cell.ground == "forest":
		tint = tint.lerp(Color("174c42") if cell.dense else Color("4a824b"),0.77)
	elif cell.ground == "rock":
		tint = tint.lerp(Color("c3ad92"),0.32)
	elif cell.water():
		tint = Color("57c2c6") if cell.ground=="ford" else Color("2689a9")
	elif cell.ground=="buildings":
		tint = Color("baa882")
	return tint.lightened(rng.randf_range(-0.035,0.035))

func _junction(p: Vector2i, side: int) -> Vector3:
	var v := _mesh_anchor(p)+corner(side)
	var n := 1
	for d: int in [side,(side+1)%6]:
		var neighbor: Vector2i = p+Rules.DIR[d]
		if map.cells.has(neighbor):
			v.y += _mesh_anchor(neighbor).y
			n += 1
	v.y /= n
	return v

func _band(a: Vector3,b: Vector3,across: Vector3,width: float,col: Color) -> void:
	var offset := across*width*0.5
	quad(a-offset,a+offset,b+offset,b-offset,col)

func _road(center: Vector3,exit: Vector3,seam: Vector3,along: Vector3) -> void:
	var across := along.cross(Vector3.UP)
	for layer in range(2):
		var lift := Vector3.UP*(0.012+layer*0.004)
		var width := 0.51 if layer == 0 else 0.39
		var col := Color("bdab80") if layer == 0 else Color("505447")
		_band(center+lift,exit+lift,across,width,col)
		_band(exit+lift,seam+lift,across,width,col)
		for j in range(6):
			triangle(center+lift,center+lift+corner(j,width*0.56),center+lift+corner(j+1,width*0.56),col)
	var start := center+along*0.28+Vector3.UP*0.021
	_band(start,start+along*0.26,across,0.037,Color("f9e3a9"))

## Each side owns the half-slope between its flat pad and the shared edge.
## Shared endpoints use both heights, shared corners use all touching heights.
func _side(p: Vector2i,side: int,tint: Color) -> void:
	var center := _mesh_anchor(p)
	var neighbor: Vector2i = p+Rules.DIR[side]
	var other := _mesh_anchor(neighbor) if map.cells.has(neighbor) else center
	var edge := map.flags(p,neighbor)
	var cliff := (edge & Terrain.CLIFF) != 0
	var left := corner(side-1)
	var right := corner(side)
	var delta := (left+right)*0.5
	var along := delta.normalized()
	var a := center+left*PAD
	var b := center+right*PAD
	var out := center+delta*PAD
	triangle(center,a,b,tint)
	var seam := center+delta
	seam.y = (center.y+other.y)*0.5
	var half := (right-left)*PAD*0.5
	var c := seam-half
	var d := seam+half
	var l := _junction(p,(side+5)%6)
	var r := _junction(p,side)
	var col := tint
	if cliff and not is_equal_approx(other.y,center.y):
		var lip := center+delta*0.94
		var e := lip-half
		var f := lip+half
		surface(a,b,f,tint)
		surface(a,f,e,tint)
		surface(a,e,l,tint)
		surface(b,r,f,tint)
		a = e
		b = f
		col = Color("53463b") if center.y > other.y else Color("75634f")
	# Make the outline part of the slope to avoid coplanar flicker.
	var cell := map.cells[p]
	var border := cell.zone!="" and (not map.cells.has(neighbor) or cell.zone!=map.cells[neighbor].zone)
	if border:
		if not borders.has(cell.zone):
			borders[cell.zone] = PackedVector3Array()
		if edge & Terrain.ROAD:
			borders[cell.zone].append_array(PackedVector3Array([l,l.lerp(c,1.5),r.lerp(d,1.5),r]))
		else:
			borders[cell.zone].append_array(PackedVector3Array([l,c,c,d,d,r]))
	var inner_c := c.lerp(a,0.076)
	var inner_d := d.lerp(b,0.076)
	surface(a,b,inner_d,col)
	surface(a,inner_d,inner_c,col)
	surface(a,inner_c,l,col)
	surface(b,r,inner_d,col)
	var line := Color("334b42")
	if cell.water():
		line = Color("9bdad7") if map.cells.has(neighbor) and not map.cells[neighbor].water() else Color("25708b")
	surface(c,d,inner_d,line)
	surface(c,inner_d,inner_c,line)
	surface(l,c,inner_c,line)
	surface(r,inner_d,d,line)
	if not map.cells.has(neighbor):
		var drop := Vector3.DOWN*0.65
		quad(l,r,r+drop,l+drop,Color("344237"))
	if cliff:
		var bar := center+delta*0.72+Vector3.UP*0.014
		var tangent := (right-left).normalized()
		_band(bar-half,bar+half,along,0.115,Color("452f23"))
		for i in range(-2,3):
			var mark := bar+tangent*(i*0.135)
			_band(mark-along*0.04-tangent*0.027,mark+along*0.04+tangent*0.027,tangent,0.07,Color("ffb260"))
	elif edge & Terrain.ROAD and cell.ground!="bridge":
		_road(center,out,seam,along)

func _cone(at: Vector3,top: Vector3,radius: float,tint: Color) -> void:
	for i in range(6):
		triangle(at+corner(i,radius),at+corner(i+1,radius),top,tint)

func _water(p: Vector2i,v: Vector3,ground: String) -> void:
	for side: int in [-1,1]:
		for i in range(3):
			var at := v+Vector3(rng.randf_range(-0.3,0.3),0.008,side*(0.46+i*0.07))
			stripe(at,rng.randf_range(0.13,0.34),0.025,Color("79d0dc"))
	if ground=="bridge":
		var axis := Vector3.RIGHT
		for delta: Vector2i in Rules.DIR:
			if map.flags(p,p+delta) & Terrain.ROAD:
				axis = point(delta).normalized()
				break
		stripe(v+Vector3.UP*0.01,SQ,0.89,Color("553723"),axis)
		for i in range(11):
			stripe(v+axis*((i-5)*SQ/11)+Vector3.UP*0.024,0.137,0.78,Color("f0b566") if i%2 else Color("d59951"),axis)
		for side: int in [-1,1]:
			var rail := v+Vector3.UP*0.035+axis.cross(Vector3.UP)*side*0.41
			stripe(rail,SQ,0.08,Color("ffda8b"),axis)
			for i in range(-1,2):
				var post := rail+axis*i*0.72
				_cone(post,post+Vector3.UP*0.16,0.082,Color("613c29"))
	elif ground=="ford":
		for i in range(-3,4):
			var stone := v+Vector3(i*0.224,0.016,0.10 if i%2==0 else -0.10)
			_cone(stone,stone+Vector3.UP*0.074,0.145,Color("ffe7ac"))

## Gabled roofs and walls use the same per-height batch as the trees.
func _house(at: Vector3,side: int) -> void:
	var axis := corner(side).normalized()
	var across := axis.cross(Vector3.UP)*0.145
	var along := axis*0.108
	var high := Vector3.UP*rng.randf_range(0.19,0.27)
	var ridge := high+Vector3.UP*0.12
	var roof := Color("a5472e") if rng.randi_range(0,2) else Color("48545f")
	for signum: int in [-1,1]:
		var a := at+along*signum
		var b := at+across*signum
		quad(a-across,a+across,a+across+high,a-across+high,Color("ffe4af"))
		quad(b-along,b+along,b+along+high,b-along+high,Color("d4b68e"))
		triangle(b-along+high,b+along+high,b+ridge,Color("ffe4af"))
		quad(a-across+high,a+across+high,at+across+ridge,at-across+ridge,roof)
		var door := a+along*signum*0.03
		quad(door-across*0.22,door+across*0.22,door+across*0.22+high*0.62,door-across*0.22+high*0.62,Color("524537"))

## A pale tower with dark window bands and a stepped roof. Leave the
## street center and the separate terrain-only picking mesh untouched.
func _tower(at: Vector3) -> void:
	for i in 4:
		var along := Vector3.RIGHT.rotated(Vector3.UP,i*PI/2)*0.156
		var across := along.cross(Vector3.UP)
		for floor_index in 5:
			var a := at+along-across+Vector3.UP*(floor_index*0.19)
			var b := a+across*2
			var h := Vector3.UP*0.19
			quad(a,b,b+h,a+h,Color("eed9ae") if i%2 else Color("bdac90"))
			var window := a+along*0.015+h*0.28+across*0.27
			quad(window,window+across*1.46,window+across*1.46+h*0.44,window+h*0.44,Color("344555"))
	stripe(at+Vector3.UP*0.954,0.36,0.36,Color("b05230"))
	stripe(at+Vector3.UP*0.962,0.26,0.26,Color("f6ce77"))

func _detail(p: Vector2i,tint: Color) -> void:
	var style := map.cells[p].style
	if map.preset.has("workshop"):
		rng.seed = int(map.preset.seed)+p.x*997+p.y*9176+style*1103515245
	_decoration(p,tint)

func _decoration(p: Vector2i,tint: Color) -> void:
	var v := point(p)
	var cell := map.cells[p]
	if cell.water():
		_water(p,v,cell.ground)
		return
	for j in range(0 if cell.road else 7):
		var t := v+Vector3(rng.randf_range(-0.40,0.40),0.006,rng.randf_range(-0.40,0.40))
		stripe(t,rng.randf_range(0.03,0.12),0.019,tint.lightened(0.17))
	if cell.ground == "open":
		return
	# Keep the middle of every pad clear for units.
	for j in range(6):
		var offset := corner(j,0.56)
		if cell.road and (map.flags(p,p+Rules.DIR[j]) & Terrain.ROAD or map.flags(p,p+Rules.DIR[(j+1)%6]) & Terrain.ROAD):
			continue
		var at := v+offset+Vector3.UP*0.008
		if cell.ground=="buildings":
			if cell.tower and j==4:
				_tower(at)
			elif cell.road or j%2==0:
				_house(at,j)
		elif cell.ground == "forest":
			if not cell.dense and j%2==1 and not cell.road:
				continue
			var height := rng.randf_range(0.43,0.63) if cell.dense else rng.randf_range(0.32,0.46)
			var green := Color("27634b") if cell.dense else Color("789a45")
			green = green.lightened(rng.randf_range(-0.15,0.18))
			_cone(at,at+Vector3.UP*height*0.75,0.155,green.darkened(0.12))
			_cone(at+Vector3.UP*height*0.32,at+Vector3.UP*height,0.116,green)
		elif j%2 == 0:
			_cone(at,at+Vector3(0.045,0.13,0),0.105,tint.darkened(0.13))

func _attach(parent: Node3D, builder: SurfaceTool, mat: Material) -> MeshInstance3D:
	var item := MeshInstance3D.new()
	item.mesh = builder.commit()
	item.material_override = mat
	parent.add_child(item)
	return item

func build(state: RefCounted) -> void:
	map = state.terrain
	add_child(landscape)
	rng.seed = int(map.preset.seed)
	var regions: Dictionary[Vector2i,Array] = {}
	for p: Vector2i in map.cells:
		var region := Vector2i(floori(p.x/8.0),floori(p.y/8.0))
		if not regions.has(region):
			regions[region] = []
		regions[region].append(p)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 1.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	# Finish one region at a time so distant scenery can be culled and
	# even the XL forest never needs a single board-sized mesh builder.
	for group: Array in regions.values():
		var details: Dictionary[int,SurfaceTool] = {}
		var region := SurfaceTool.new()
		region.begin(Mesh.PRIMITIVE_TRIANGLES)
		for p: Vector2i in group:
			mesh_builder = region
			faces = PackedVector3Array()
			var tint := _base(p)
			for side in range(6):
				_side(p,side,tint)
			collision[p] = faces
			var cell := map.cells[p]
			if cell.road and cell.ground == "open":
				continue
			if not details.has(cell.level):
				details[cell.level] = SurfaceTool.new()
				details[cell.level].begin(Mesh.PRIMITIVE_TRIANGLES)
			mesh_builder = details[cell.level]
			_detail(p,tint)
		_attach(landscape,region,mat)
		for level: int in details:
			if not scenery.has(level):
				scenery[level] = Node3D.new()
				add_child(scenery[level])
				scenery[level].position.y = (level-1)*RISE
			_attach(scenery[level],details[level],mat)
	mesh_builder = null
	reset_models(state)

func reset_models(state: RefCounted) -> void:
	for model in models:
		model.free()
	models.clear()
	extend_models(state)

## TEST battles grow their public slot list at each turn boundary.
## Leave existing meshes intact when adding spare slots or editing a unit.
func extend_models(state: RefCounted) -> void:
	for i in range(models.size(),state.units.size()):
		var vehicle := Node3D.new()
		add_child(vehicle)
		models.append(vehicle)
		var u: Dictionary = state.units[i]
		if u.has("pos"):
			make_model(vehicle,u.code,TEAMS[state.color_id(u.team)])

func sync_editor(state: RefCounted) -> void:
	for i in models.size():
		var u: Dictionary = state.units[i]
		var model := models[i]
		if model.get_child_count()==0:
			continue
		if u.has("pos") and model.get_meta("kind")==u.code and model.get_meta("tint")==TEAMS[state.color_id(u.team)]:
			continue
		for child in model.get_children():
			child.free()

func box(root: Node3D, at: Vector3, dims: Vector3, tint: Color) -> void:
	var item := MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size = dims
	var mat := StandardMaterial3D.new()
	mat.albedo_color = tint
	shape.material = mat
	item.mesh = shape
	root.add_child(item)
	item.position = at

func make_model(root: Node3D, kind: String, tint: Color) -> void:
	root.set_meta("kind",kind)
	root.set_meta("tint",tint)
	var dark := Color("19292c")
	var body := tint.darkened(0.25)
	if kind=="ATGM":
		# Two crew flanking a horizontal launch tube on a low mount.
		for side in [-1,1]:
			var at := Vector3(-0.15,0,side*0.31)
			box(root,at+Vector3.UP*0.17,Vector3(0.26,0.34,0.23),tint)
			box(root,at+Vector3.UP*0.44,Vector3(0.21,0.20,0.21),body)
			box(root,at+Vector3.UP*0.54,Vector3(0.24,0.06,0.24),tint)
		box(root,Vector3(0.06,0.18,0),Vector3(0.16,0.36,0.14),dark)
		box(root,Vector3(0.07,0.50,-0.13),Vector3(0.24,0.13,0.12),tint)
		for end in [-1,0,1]:
			var tube := CylinderMesh.new()
			tube.radial_segments = 10
			tube.top_radius = 0.125 if end==0 else 0.15
			tube.bottom_radius = tube.top_radius
			tube.height = 0.88 if end==0 else 0.10
			var mat := StandardMaterial3D.new()
			mat.albedo_color = body if end==0 else dark
			var part := MeshInstance3D.new()
			part.mesh = tube
			part.material_override = mat
			part.rotation.z = PI/2
			part.position = Vector3(0.06+end*0.44,0.43,0)
			root.add_child(part)
		return
	if kind=="SCT":
		# A spotter with binoculars and a kneeling rifleman.
		for side in [-1,1]:
			var at := Vector3(side*0.14,0,side*0.24)
			var h := 0.39 if side<0 else 0.26
			box(root,at+Vector3.UP*h/2,Vector3(0.26,h,0.27),body)
			box(root,at+Vector3(-0.15,h*0.62,0),Vector3(0.12,0.24,0.22),dark)
			box(root,at+Vector3.UP*(h+0.09),Vector3(0.21,0.19,0.21),tint)
			box(root,at+Vector3.UP*(h+0.18),Vector3(0.27,0.07,0.27),tint)
			if side<0:
				for eye in [-1,1]:
					box(root,at+Vector3(0.17,h+0.10,eye*0.065),Vector3(0.19,0.09,0.09),dark)
			else:
				box(root,at+Vector3(0.16,h,0.11),Vector3(0.51,0.08,0.07),dark)
				box(root,at+Vector3(0.48,h,0.11),Vector3(0.16,0.055,0.055),body)
		return
	if kind in ["INF","HAT"]:
		if kind=="HAT":
			box(root,Vector3(0.13,0.27,0),Vector3(0.22,0.37,0.57),tint)
			box(root,Vector3(0.39,0.34,0),Vector3(0.76,0.13,0.12),dark)
			box(root,Vector3(0.76,0.34,0),Vector3(0.14,0.17,0.16),body)
		for at in [Vector3(-0.26,0,0.29),Vector3(-0.26,0,-0.29),Vector3(0.28,0,0)]:
			box(root,at+Vector3.UP*0.2,Vector3(0.24,0.4,0.29),body)
			box(root,at+Vector3.UP*0.48,Vector3(0.21,0.2,0.21),tint)
			box(root,at+Vector3(0.19,0.3,0.1),Vector3(0.44,0.08,0.07),dark)
		return
	box(root,Vector3(0,0.24,0),Vector3(1.06,0.29,0.55),body)
	for side in [-1,1]:
		if kind in ["MBT","IFV","SPG"]:
			box(root,Vector3(0,0.16,side*0.34),Vector3(1.15,0.29,0.2),dark)
			box(root,Vector3(0,0.32,side*0.34),Vector3(1.12,0.05,0.2),body)
		else:
			for dx in [-0.33,0.33]:
				box(root,Vector3(dx,0.16,side*0.28),Vector3(0.28,0.31,0.14),dark)
	if kind=="SPG":
		# Rear fighting compartment and elevated gun on a tracked hull.
		box(root,Vector3(-0.2,0.5,0),Vector3(0.69,0.36,0.60),tint)
		box(root,Vector3(-0.28,0.71,0.10),Vector3(0.28,0.06,0.23),body)
		box(root,Vector3(0.16,0.56,0),Vector3(0.20,0.24,0.32),dark)
		var mount := Node3D.new()
		root.add_child(mount)
		mount.position = GUN_MOUNT
		mount.rotation.z = GUN_PITCH
		box(mount,Vector3(0.44,0,0),Vector3(0.88,0.085,0.085),dark)
		box(mount,Vector3(0.15,0,0),Vector3(0.30,0.14,0.14),body)
		box(mount,Vector3(0.87,0,0),Vector3(0.13,0.13,0.14),tint)
	elif kind=="IFV":
		# High troop compartment with twin rear doors and a forward cupola.
		box(root,Vector3(-0.15,0.44,0),Vector3(0.82,0.21,0.60),body)
		for side in [-1,1]:
			box(root,Vector3(-0.57,0.34,side*0.135),Vector3(0.035,0.34,0.23),tint)
			box(root,Vector3(-0.27,0.56,side*0.15),Vector3(0.36,0.05,0.22),tint)
			for i in 3:
				box(root,Vector3(-0.42+0.15*i,0.46,side*0.31),Vector3(0.09,0.07,0.025),dark)
		box(root,Vector3(0.19,0.59,0),Vector3(0.39,0.19,0.38),tint)
		box(root,Vector3(0.54,0.61,0),Vector3(0.53,0.065,0.065),dark)
		box(root,Vector3(0.1,0.77,-0.12),Vector3(0.025,0.39,0.025),dark)
	elif kind == "MBT":
		box(root,Vector3(-0.06,0.49,0),Vector3(0.57,0.23,0.51),tint)
		box(root,Vector3(0.5,0.51,0),Vector3(0.79,0.105,0.105),dark)
		box(root,Vector3(-0.12,0.63,0.07),Vector3(0.21,0.05,0.2),body)
	else:
		box(root,Vector3(-0.1,0.45,0),Vector3(0.72,0.25,0.52),tint)
		box(root,Vector3(0.27,0.46,0),Vector3(0.05,0.18,0.45),dark)
		if kind == "CMD":
			box(root,Vector3(-0.34,0.74,0.15),Vector3(0.035,0.5,0.035),dark)
			box(root,Vector3(-0.34,0.99,0.15),Vector3(0.12,0.06,0.12),tint)
