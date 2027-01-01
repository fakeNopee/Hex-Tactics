extends RefCounted

## Draft changes are isolated until a complete stroke is committed. A preview
## contains the actual indices, including reflected connections and ownership.
const Layout := preload("res://simulation/map_layout.gd")
const SPAWN := Layout.STRIDE
const MODES := ["Brush","Box","Fill","Copy","Paste"]
const SYMMETRY := ["Off","Left / right","Top / bottom","Rotate 180°"]
var map: Layout
var layer := Layout.KIND
var value := 1
var radius := 0
var mode := "Brush"
var symmetry := 0
var mirror_zone := -1
var random_styles: Array[int] = []
var erasing := false
var origin := -1
var last := -1
var targets: Dictionary[int,bool] = {}
var edges: Dictionary[Vector2i,bool] = {}
var clipboard := {}
var paste := {}
var error := ""
var undo: Array[Dictionary] = []
var redo: Array[Dictionary] = []
var revision := 0

func _init(layout: Layout) -> void:
	map = layout

func _commit(before: Dictionary) -> void:
	if before.tiles==map.tiles and before.zones==map.zones and before.spawns==map.spawns:
		return
	# Retain a compressed snapshot per stroke, not a full XL grid per click.
	before.tiles = before.tiles.to_byte_array().compress(FileAccess.COMPRESSION_FASTLZ)
	undo.append(before)
	redo.clear()
	revision += 1

func history(forward: bool) -> void:
	cancel()
	var source := redo if forward else undo
	if source.is_empty():
		return
	var dest := undo if forward else redo
	var current := map.snapshot()
	current.tiles = current.tiles.to_byte_array().compress(FileAccess.COMPRESSION_FASTLZ)
	dest.append(current)
	var previous: Dictionary = source.pop_back()
	previous.tiles = previous.tiles.decompress(map.tiles.size()*4,FileAccess.COMPRESSION_FASTLZ).to_int32_array()
	map.restore(previous)
	clipboard.clear()
	if mode=="Paste":
		mode = "Brush"
	mirror_zone = -1
	revision += 1

func sector(id: int,title: String,income: int) -> bool:
	if id<0 or id>map.zones.size() or id>=15 or not Layout.valid_name(title,14) or income<0 or income>999:
		return false
	for i in map.zones.size():
		if i!=id and map.zones[i][0].to_lower()==title.to_lower():
			return false
	var before := map.snapshot()
	if id==map.zones.size():
		map.zones.append([title,income])
	else:
		map.zones[id] = [title,income]
	_commit(before)
	return true

func delete_sector(id: int) -> void:
	if id<0 or id>=map.zones.size():
		return
	var before := map.snapshot()
	for i in map.width*map.height:
		var z := map.read(i,Layout.ZONE)
		if z>=id:
			map.tiles[i*Layout.STRIDE+Layout.ZONE] = -1 if z==id else z-1
	map.zones.remove_at(id)
	clipboard.clear()
	mirror_zone = -1
	_commit(before)

func _twin(i: int) -> int:
	var p := map.point(i)
	var x := p.x*2+p.y
	var r := p.y
	if symmetry in [1,3]:
		var axis := -2 if map.width%2==0 else 0
		if map.height%2==0 and symmetry==3:
			axis += 1
		x = axis-x
	if symmetry in [2,3]:
		r = -p.y-1+map.height%2
	if (x-r)%2!=0:
		return -1
	return map.index(Vector2i((x-r)>>1,r))

func _mark(i: int) -> void:
	if i<0:
		return
	targets[i] = false
	if symmetry==0:
		return
	var twin := _twin(i)
	if twin<0:
		error = "Mirror leaves the grid. Change symmetry or move the stroke."
	elif twin!=i and not targets.has(twin):
		targets[twin] = true

func _edge(a: int,b: int) -> void:
	if a==b or a<0 or b<0:
		return
	edges[Vector2i(a,b)] = true
	if symmetry!=0:
		var first := _twin(a)
		var second := _twin(b)
		if first>=0 and second>=0:
			edges[Vector2i(first,second)] = true

func _stamp(i: int) -> void:
	var p := map.point(i)
	for x in range(-radius,radius+1):
		for y in range(maxi(-radius,-radius-x),mini(radius,radius-x)+1):
			_mark(map.index(p+Vector2i(x,y)))

func _fill(i: int) -> void:
	var pending: Array[int] = [i]
	var seen := {i:true}
	var sample := map.read(i,layer)
	while not pending.is_empty():
		var at: int = pending.pop_back()
		_mark(at)
		for d: Vector2i in Layout.DIR:
			var next := map.index(map.point(at)+d)
			if next>=0 and not seen.has(next) and map.read(next,layer)==sample:
				seen[next] = true
				pending.append(next)

func cancel() -> void:
	origin = -1
	last = -1
	targets.clear()
	edges.clear()
	paste.clear()
	error = ""

func begin(i: int,erase: bool) -> void:
	cancel()
	if i<0:
		return
	erasing = erase
	origin = i
	extend(i)

func extend(i: int) -> void:
	if i<0 or last==i or origin<0:
		return
	var p := map.point(i)
	if mode=="Copy" or (mode=="Box" and layer not in [SPAWN,Layout.ROAD,Layout.CLIFF]):
		targets.clear()
		error = ""
		var x := i%map.width
		var x0 := origin%map.width
		var top := mini(origin-origin%map.width,i-x)
		var bottom := maxi(origin-origin%map.width,i-x)
		for row in range(top,bottom+1,map.width):
			for col in range(mini(x,x0),maxi(x,x0)+1):
				if mode=="Copy":
					targets[row+col] = false
				else:
					_mark(row+col)
	elif mode=="Paste":
		targets.clear()
		paste.clear()
		error = ""
		if clipboard.is_empty():
			error = "Copy a region first."
		for delta: Vector2i in clipboard:
			var dest := map.index(p+delta)
			if dest<0:
				error = "The copied region must fit on the map."
				continue
			_mark(dest)
			paste[dest] = delta
			if symmetry and _twin(dest)>=0:
				paste[_twin(dest)] = delta
	elif layer==SPAWN:
		targets.clear()
		error = ""
		_mark(i)
	elif layer in [Layout.ROAD,Layout.CLIFF]:
		_line(i,true)
	elif mode=="Fill":
		if last<0:
			_fill(i)
	else:
		_line(i,false)
	last = i

func _line(i: int,link: bool) -> void:
	var a := map.point(last if last>=0 else i)
	var b := map.point(i)
	var delta := b-a
	var length := maxi(maxi(absi(delta.x),absi(delta.y)),absi(delta.x+delta.y))
	var previous := last
	for j in range(0 if length==0 else 1,length+1):
		var q := Vector2(a).lerp(Vector2(b),float(j)/maxi(1,length))
		var p := Vector2i(q.round())
		var z := roundi(-q.x-q.y)
		var diff := (Vector2(p)-q).abs()
		if diff.x>diff.y and diff.x>absf(z+q.x+q.y):
			p.x = -z-p.y
		elif diff.y>absf(z+q.x+q.y):
			p.y = -z-p.x
		var n := map.index(p)
		if n<0:
			error = "Path leaves the map."
			return
		if link:
			_mark(n)
			_edge(previous,n)
		else:
			_stamp(n)
		previous = n

func _write_edge(a: int,b: int,kind: int,on: bool) -> void:
	var d := Layout.DIR.find(map.point(b)-map.point(a))
	if d<0:
		return
	var at := (a if d<3 else b)*Layout.STRIDE+kind
	var bit := 1<<(d%3)
	if on:
		map.tiles[at] |= bit
	else:
		map.tiles[at] &= ~bit

func _copy() -> void:
	clipboard.clear()
	var anchor := map.point(targets.keys()[0])
	for i: int in targets:
		var p := map.point(i)
		var k := i*Layout.STRIDE
		var row := map.tiles.slice(k,k+Layout.STRIDE)
		for d in 3:
			if not targets.has(map.index(p+Layout.DIR[d])):
				row[Layout.ROAD] &= ~(1<<d)
				row[Layout.CLIFF] &= ~(1<<d)
		clipboard[p-anchor] = row
	mode = "Paste"

func _paste(i: int,swap: bool) -> void:
	var row: PackedInt32Array = clipboard[paste[i]]
	for field in [Layout.KIND,Layout.HEIGHT,Layout.ZONE,Layout.DEPLOY,Layout.STYLE]:
		var v := row[field]
		if field==Layout.DEPLOY and swap and v>=0:
			v = 1-v
		map.tiles[i*Layout.STRIDE+field] = v
	for d in 3:
		if not clipboard.has(paste[i]+Layout.DIR[d]):
			continue
		var j := map.index(map.point(last)+paste[i]+Layout.DIR[d])
		if targets[i]:
			j = _twin(j)
		for kind in [Layout.ROAD,Layout.CLIFF]:
			_write_edge(i,j,kind,(row[kind]&(1<<d))!=0)

func finish() -> String:
	var result := error
	if result=="" and not targets.is_empty():
		if mode=="Copy":
			_copy()
			result = "Copied. Point at the new upper left corner and click to paste."
		else:
			var before := map.snapshot()
			result = _apply()
			if result!="":
				map.restore(before)
			else:
				_commit(before)
	cancel()
	return result

func _apply() -> String:
	if mode!="Paste" and layer in [Layout.ROAD,Layout.CLIFF]:
		if edges.is_empty():
			return "Drag across adjacent hexes to draw an edge."
		for pair: Vector2i in edges:
			_write_edge(pair.x,pair.y,layer,not erasing)
		return ""
	if mode!="Paste" and layer==Layout.ZONE and value>=map.zones.size() and not erasing:
		return "Add a zone first."
	for i: int in targets:
		var swap := targets[i] and symmetry in [1,3]
		if mode=="Paste":
			_paste(i,swap)
			continue
		var v := value
		if erasing:
			v = 1 if layer==Layout.HEIGHT else -1 if layer in [Layout.DEPLOY,Layout.ZONE] else 0
		elif swap and layer in [Layout.DEPLOY,SPAWN]:
			v = 1-v
		elif swap and layer==Layout.ZONE and mirror_zone>=0:
			v = mirror_zone
		if layer==SPAWN:
			if erasing:
				var prior := map.spawns.find(i)
				if prior>=0:
					map.spawns[prior] = -1
			elif symmetry!=0 and (targets.size()!=2 or symmetry==2):
				return "Use separate spawns or mirror left to right."
			else:
				map.spawns[v] = i
			continue
		if layer==Layout.STYLE and not erasing and value<0:
			if random_styles.is_empty():
				return "Select a style for the random pool."
			var choices := random_styles.duplicate()
			if choices.size()>1:
				choices.erase(map.read(i,layer))
			v = choices.pick_random()
		map.tiles[i*Layout.STRIDE+layer] = v
	return ""
